import AppKit
import Combine
import SwiftUI

/// AppKit 管理菜单栏位置和弹窗生命周期，内容直接观察设置、权限和更新状态。
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private static let symbolPointSize: CGFloat = 15
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let permissions: PermissionsManager
    private var cancellables: Set<AnyCancellable> = []

    init(
        updateChecker: UpdateChecker,
        permissions: PermissionsManager,
        settings: SettingsStore,
        onOpenSettings: @escaping () -> Void,
        onOpenGuide: @escaping () -> Void
    ) {
        self.permissions = permissions
        super.init()

        let host = NSHostingController(rootView: MenuBarView(
            settings: settings, permissions: permissions, updateChecker: updateChecker,
            dismiss: { [weak popover] in popover?.performClose(nil) },
            onOpenSettings: onOpenSettings, onOpenGuide: onOpenGuide
        ))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        let button = statusItem.button
        button?.toolTip = String(localized: "Napoleon — window switcher")
        button?.target = self
        button?.action = #selector(togglePopover(_:))
        updateIcon()

        updateChecker.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let button = self?.statusItem.button else { return }
                if case .available = status {
                    button.imagePosition = .imageLeading
                    button.title = " •"
                } else {
                    button.title = ""
                    button.imagePosition = .imageOnly
                }
            }
            .store(in: &cancellables)

        permissions.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
    }

    @objc private func togglePopover(_ button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        permissions.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        statusItem.button?.highlight(true)
        permissions.setVisible(true, for: .menu)
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
        permissions.setVisible(false, for: .menu)
    }

    // MARK: - 图标

    /// 平时显示 N4 双角帽模板，由 AppKit 处理菜单高亮。无法切换窗口时优先显示警示。
    private func updateIcon() {
        guard permissions.canSwitch else {
            let configuration = NSImage.SymbolConfiguration(pointSize: Self.symbolPointSize, weight: .regular)
            let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            warning?.isTemplate = true
            statusItem.button?.image = warning
            return
        }

        // 资产目录里已经标了 `template-rendering-intent: template`，这里再显式置一次
        // `isTemplate`，避免将来有人改了资产属性却不知道菜单栏依赖它。
        let icon = NSImage(named: "MenuBarIcon")
        icon?.isTemplate = true
        icon?.accessibilityDescription = "Napoleon"
        statusItem.button?.image = icon
    }
}
