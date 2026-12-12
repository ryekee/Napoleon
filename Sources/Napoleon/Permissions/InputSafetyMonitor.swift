import Carbon
import Foundation

/// 只负责转发去抖后的通知。权限值由 PermissionsManager 统一读取。
@MainActor
final class InputSafetyMonitor {
    nonisolated static var isSecureInputEnabled: Bool { IsSecureEventInputEnabled() }
    var onAccessibilityChanged: (() -> Void)?

    private var isObserving = false

    /// Fix Y6 debounce delay: `"com.apple.accessibility.api"` can arrive before this process's own
    /// TCC cache has updated, so an immediate `AXIsProcessTrusted()` re-check can read a stale value.
    /// Waiting a beat lets the cache catch up before we re-check and notify.
    private static let debounceInterval: TimeInterval = 0.5
    private var pendingRecheck: DispatchWorkItem?

    /// 订阅 `"com.apple.accessibility.api"` distributed notification——事件驱动，不是轮询，
    /// 系统在辅助功能授权状态变化时才会广播它。
    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(accessibilityStatusChanged),
            name: Notification.Name("com.apple.accessibility.api"),
            object: nil
        )
    }

    func stopObserving() {
        guard isObserving else { return }
        isObserving = false
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: Notification.Name("com.apple.accessibility.api"),
            object: nil
        )
        pendingRecheck?.cancel()
        pendingRecheck = nil
    }

    /// Fix Y6: debounce ~0.5s on main before re-checking `AXIsProcessTrusted()`, and coalesce rapid
    /// repeats (e.g. the notification firing more than once in quick succession) into a single
    /// re-check + callback instead of one per notification.
    @objc private func accessibilityStatusChanged(_ notification: Notification) {
        pendingRecheck?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.pendingRecheck = nil
            self?.onAccessibilityChanged?()
        }
        pendingRecheck = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceInterval, execute: workItem)
    }

    isolated deinit { stopObserving() }
}
