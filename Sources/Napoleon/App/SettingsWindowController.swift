import AppKit
import Combine
import NapoleonCore
import SwiftUI

/// AppKit owns activation and window lifetime. SwiftUI owns tab selection and content.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let preferredSize = NSSize(width: 544, height: 670)

    private let navigation = SettingsNavigation()
    private let makeContent: (SettingsNavigation) -> AnyView

    /// 设置窗口显示/关闭时回调（`visible == true` = 已显示）。调用方据此请求一次窗口列表刷新——
    /// 见 `applyActivationPolicy` 说明：策略变化不产生任何系统通知。
    ///
    /// `closingWindowID` 只在关闭时非 `nil`，是这扇窗口的 `CGWindowID`。调用方要拿它**同步**把窗口
    /// 从列表里摘掉（`WindowStore.forget(windowID:)`），不能只靠刷新：刷新是 200ms 的 debounce，
    /// 这段空窗期里窗口仍在列表中且句柄仍然有效，被选中就会把 Napoleon 提到一个不存在的窗口上。
    var onVisibilityChanged: ((_ visible: Bool, _ closingWindowID: WindowID?) -> Void)?

    var onPermissionsVisibilityChanged: ((Bool, PermissionsManager.Surface) -> Void)?

    private var window: NSWindow?
    private var guide: NSWindow?
    private var guideShowsPermissions = false
    private var onGuideDismissed: (() -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    init(makeContent: @escaping (SettingsNavigation) -> AnyView) {
        self.makeContent = makeContent
        super.init()

        // 切页只更新标题和权限轮询，内容自己滚动，窗口保持原位。
        navigation.$tab
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in
                self?.window?.title = tab.title
                self?.updatePermissionsVisibility()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification, object: NSApp)
            .sink { [weak self] _ in self?.applyActivationPolicy(settingsVisible: false) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification, object: NSApp)
            .sink { [weak self] _ in
                guard let self, hasVisibleWindow() else { return }
                applyActivationPolicy(settingsVisible: true)
            }
            .store(in: &cancellables)
    }

    /// 显示设置窗口：首次调用建窗，之后复用同一个（不会开出第二个）。
    ///
    /// `NSApp.activate` 必须有——Napoleon 平时是 `.accessory`，进程不参与前台切换，
    /// 只 `makeKeyAndOrderFront` 的话窗口会垫在当前 App 后面，用户以为「点了没反应」。
    func show() {
        if window == nil {
            buildWindow()
        } else {
            fitToScreen()
        }
        if let window { present(window) }
    }

    /// 引导和设置共享激活策略与窗口登记。引导关闭后释放示例和输入内容。
    func showGuide(step: OnboardingStep, settings: SettingsStore, permissions: PermissionsManager) {
        if let guide {
            present(guide)
            return
        }
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: OnboardingView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.title = String(localized: "Welcome to Napoleon")
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.tabbingMode = .disallowed
        panel.delegate = self
        guide = panel
        onGuideDismissed = { settings.dismissGuide() }
        let view = OnboardingView(
            step: step, settings: settings, permissions: permissions,
            onPermissionPage: { [weak self, weak panel] visible in
                guard let self, let panel, panel === guide else { return }
                guideShowsPermissions = visible
                updatePermissionsVisibility()
            },
            close: { [weak panel] in panel?.performClose(nil) }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.safeAreaRegions = []
        panel.contentView = hosting
        panel.center()
        present(panel)
    }

    private func hasVisibleWindow(excluding other: NSWindow? = nil) -> Bool {
        [window, guide].compactMap { $0 }.contains { $0 !== other && $0.isVisible && !$0.isMiniaturized }
    }

    private func present(_ panel: NSWindow) {
        // 先切策略再激活：`.regular` 之后这个进程才算「有前台身份」的普通 App，激活与置前才
        // 按常规窗口的方式生效。
        applyActivationPolicy(settingsVisible: true)
        NSApp.activate(ignoringOtherApps: true)   // accessory App 自我激活是允许的
        panel.makeKeyAndOrderFront(nil)
        onVisibilityChanged?(true, nil)
        updatePermissionsVisibility()
    }

    /// 设置窗口可见且 Napoleon 在前台时，显示 Dock 图标。
    ///
    /// 平时 Napoleon 是 `.accessory`（对应 Info.plist 的 `LSUIElement`）：没有 Dock 图标、
    /// 不参与前台切换——菜单栏工具该有的样子。设置窗口在前台时它是一扇普通窗口，Dock 里理应有
    /// 图标，所以那时提升为 `.regular`。
    ///
    /// **不能一直保持 `.regular`**（最初就是这么写的，导致了一个严重回归）：普通 App 在自己不
    /// 处于前台时无权激活别的 App（macOS 14 协作式激活的防抢焦点规则），而 Napoleon 恰恰总是在
    /// 后台完成激活——切换器会因此彻底失效，目标窗口只升到「次前台」。所以绑定的是**前台状态**
    /// 而不是「窗口是否存在」：Napoleon 退到后台或被 `WindowFocuser` 切去别的 App 时都会降回
    /// `.accessory`。应用内窗口之间切换焦点时，进程仍可保持前台身份。
    /// 设置窗口出现在切换器列表里则与策略无关，由 `WindowEnumerator` 无条件纳入
    /// 自身进程来保证。
    ///
    /// **策略变化不产生任何系统通知**（既不是 launch 也不是 terminate），所以窗口开/关时要显式
    /// 请求一次窗口列表刷新，否则设置窗口要么进不了列表，要么关掉之后还赖在列表里。
    private func applyActivationPolicy(settingsVisible: Bool) {
        let policy: NSApplication.ActivationPolicy = settingsVisible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        guard settingsVisible else { return }

        // Dock tile 的图标要**显式喂**给 AppKit。运行时才从 `.accessory` 提升上来的进程，
        // LaunchServices 当初是按「无图标的 agent」注册的，Dock 这时新建的 tile 不会回头去
        // bundle 里取 `CFBundleIconName`——结果就是一个空白图标。
        NSApp.applicationIconImage = Self.appIcon
    }

    /// App 图标的可靠来源：优先资产目录，退回 bundle 自己的图标。设置页也复用此图标。
    static var appIcon: NSImage {
        NSImage(named: "AppIcon") ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        applyActivationPolicy(settingsVisible: NSApp.isActive && hasVisibleWindow(excluding: closing))
        // 把 `CGWindowID` 一起交出去，让调用方同步摘掉它——只请求刷新会留下 200ms 的幽灵窗口，
        // 见 `onVisibilityChanged` 的文档。`windowNumber` 在窗口关闭前取，关闭后就取不到了。
        let closingID = WindowID(exactly: closing.windowNumber)
        onVisibilityChanged?(false, closingID)
        if closing === guide {
            guide = nil
            guideShowsPermissions = false
            onPermissionsVisibilityChanged?(false, .onboarding)
            onGuideDismissed?()
            onGuideDismissed = nil
        } else {
            onPermissionsVisibilityChanged?(false, .permissions)
        }
    }

    /// 设置窗口成为前台（菜单栏打开、Dock 点击、或从切换器切回来）——提升为 `.regular` 拿回
    /// Dock 图标。切换器把它切回来时走的是 `SelfFrontProcess` 的私有前置，激活后这个回调随之
    /// 触发，Dock 图标因此自然恢复。
    func windowDidBecomeKey(_ notification: Notification) {
        applyActivationPolicy(settingsVisible: true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updatePermissionsVisibility()
    }

    private func updatePermissionsVisibility() {
        let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        onPermissionsVisibilityChanged?(visible && navigation.tab == .permissions, .permissions)
        let guiding = guide?.isVisible == true && guide?.occlusionState.contains(.visible) == true
        onPermissionsVisibilityChanged?(guiding && guideShowsPermissions, .onboarding)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        applyActivationPolicy(settingsVisible: NSApp.isActive && hasVisibleWindow(excluding: window))
    }

    private func buildWindow() {
        let hosting = NSHostingView(rootView: makeContent(navigation))
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: Self.preferredSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.hints = navigation.keyHints
        window.choices = navigation.choices
        window.title = navigation.tab.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.contentView = hosting
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NapoleonSettingsWindow")
        if !window.setFrameUsingName("NapoleonSettingsWindow") { window.center() }
        self.window = window
        fitToScreen()
    }

    // Keep the saved top edge where possible, including after changing displays.
    private func fitToScreen() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = NSSize(width: Self.preferredSize.width, height: min(Self.preferredSize.height, visible.height - 24))
        let x = min(max(window.frame.minX, visible.minX), visible.maxX - size.width)
        let y = min(max(window.frame.maxY - size.height, visible.minY), visible.maxY - size.height)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
}
