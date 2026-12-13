import AppKit
import ApplicationServices
import CoreGraphics
import os

/// 系统授权与热键监听是否就绪分别来自 TCC 和正在工作的 event tap。
/// 辅助功能是切换的必要条件。缺少可选录屏权限时仅在相关界面可见期间轮询。
@MainActor
final class PermissionsManager: ObservableObject {
    private static let logger = Logger(subsystem: "com.napoleon.Napoleon", category: "PermissionsManager")

    enum Surface { case menu, permissions, onboarding }
    typealias Access = (accessibility: Bool, screenRecording: Bool)

    @Published private(set) var accessibilityTrusted: Bool
    @Published private(set) var screenRecordingGranted: Bool
    @Published var hotkeyState: HotkeyManager.State = .stopped
    var canSwitch: Bool { accessibilityTrusted && hotkeyState == .running }
    var isPolling: Bool { pollTimer != nil }
    var isMenuVisible: Bool { visible.contains(.menu) }
    var onPreviewsGranted: (() -> Void)?

    private let checkAccess: () -> Access
    private var updateAccess: ((Bool) -> Void)?
    private var visible: Set<Surface> = []
    private var pollTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    init(checkAccess: @escaping () -> Access = { (AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()) }) {
        self.checkAccess = checkAccess
        let access = checkAccess()
        accessibilityTrusted = access.accessibility
        screenRecordingGranted = access.screenRecording
    }

    func start(updateAccess: @escaping (Bool) -> Void) {
        guard activationObserver == nil else { return }
        self.updateAccess = updateAccess
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(retryUnavailable: true) }
        }
        refresh(retryUnavailable: true)
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        updateAccess?(false)
        updateAccess = nil
        visible.removeAll()
    }

    isolated deinit { stop() }

    func setVisible(_ isVisible: Bool, for surface: Surface) {
        if isVisible {
            guard visible.insert(surface).inserted else { return }
            if surface != .menu {
                refresh()
                return
            }
        } else {
            visible.remove(surface)
        }
        syncPolling()
    }

    func refresh(retryUnavailable: Bool = false) {
        let access = checkAccess()
        let changed = access.accessibility != accessibilityTrusted
        if changed {
            accessibilityTrusted = access.accessibility
            Self.logger.notice("Accessibility changed: \(access.accessibility, privacy: .public)")
        }
        if access.screenRecording != screenRecordingGranted {
            screenRecordingGranted = access.screenRecording
            // 已在运行的窗口服务立即刷新预览映射。首次启动时由 start() 完成枚举。
            if screenRecordingGranted && accessibilityTrusted && !changed {
                onPreviewsGranted?()
            }
            Self.logger.notice("Screen Recording changed: \(access.screenRecording, privacy: .public)")
        }
        if changed || (retryUnavailable && (hotkeyState == .stopped || hotkeyState == .unavailable)) {
            updateAccess?(access.accessibility)
        }
        syncPolling()
    }

    private func syncPolling() {
        guard activationObserver != nil,
              !accessibilityTrusted || (!screenRecordingGranted && !visible.isEmpty) else {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }
        guard !isPolling else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - 跳转系统设置

    /// 仅在用户主动请求时让系统登记 Napoleon。系统弹窗异步返回，实际结果以 refresh 为准。
    func requestAccessibilityAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        refresh()
    }

    /// 打开「隐私与安全性 › 辅助功能」。用 `x-apple.systempreferences:` scheme——从 Ventura 起
    /// 这是官方支持的深链方式（旧的 `Security` prefPane 路径在新系统上会打不开或落到错误面板）。
    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    /// 打开「隐私与安全性 › 屏幕录制」。
    func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    /// 触发系统的屏幕录制授权弹窗（只有从未做过选择时系统才会弹；已拒绝过则无反应，那种情况要靠
    /// 上面的跳转让用户手动改）。返回值即调用后系统报告的授权结果，这里不用它——一律走 `refresh()`
    /// 统一更新状态。
    func requestScreenRecordingAccess() {
        _ = CGRequestScreenCaptureAccess()
        refresh()
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
