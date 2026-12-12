public struct WindowState: Equatable, Sendable {
    public var windows: [WindowInfo]
    public var mru: MRUTracker

    public init(windows: [WindowInfo] = [], mru: MRUTracker = .init()) {
        self.windows = windows
        self.mru = mru
    }
}

/// 每次审计对已知窗口的判断。没有读到窗口或探测失败时，保留原来的生命周期。
public enum WindowPresence: Equatable, Sendable {
    case present, absent, unknown
}

/// 用户可切换窗口的唯一语义状态。
///
/// 只有 AX 语义证据可以创建目标；Window Server / ScreenCaptureKit 只能更新已知目标。
/// 完整 AX 审计也不会直接删除：第一次确定缺失先隔离，下一次独立完整审计仍缺失才移除。
public struct CanonicalWindowRegistry: Equatable, Sendable {
    private enum Lifecycle: Equatable, Sendable {
        case active
        case quarantined
    }

    private struct Target: Equatable, Sendable {
        var info: WindowInfo
        var lifecycle: Lifecycle
    }

    private var targets: [WindowID: Target]
    private var insertionOrder: [WindowID]
    private var mru: MRUTracker

    public init(initialState: WindowState = .init()) {
        targets = [:]
        insertionOrder = []
        for window in initialState.windows where targets[window.id] == nil {
            targets[window.id] = Target(info: window, lifecycle: .active)
            insertionOrder.append(window.id)
        }

        var ranked = Set<WindowID>()
        var order: [WindowID] = []
        for id in initialState.mru.order where targets[id] != nil && ranked.insert(id).inserted {
            order.append(id)
        }
        order.append(contentsOf: insertionOrder.filter { ranked.insert($0).inserted })
        mru = MRUTracker(order: order)
    }

    /// 隔离目标不参与展示，但仍保留 MRU 排名，避免瞬态漏枚举破坏历史。
    public var state: WindowState {
        WindowState(windows: activeWindows(in: insertionOrder), mru: mru)
    }

    /// Every registered window has an MRU entry, including newly observed background windows.
    public var windowsInFocusOrder: [WindowInfo] { activeWindows(in: mru.order) }

    private func activeWindows(in order: [WindowID]) -> [WindowInfo] {
        var windows: [WindowInfo] = []
        windows.reserveCapacity(order.count)
        for id in order {
            guard let target = targets[id], target.lifecycle == .active else { continue }
            windows.append(target.info)
        }
        return windows
    }

    public var allWindows: [WindowInfo] {
        insertionOrder.compactMap { targets[$0]?.info }
    }

    public var allWindowIDs: Set<WindowID> {
        Set(targets.keys)
    }

    public func window(_ id: WindowID) -> WindowInfo? {
        targets[id]?.info
    }

    public func contains(_ id: WindowID, pid: ProcessID) -> Bool {
        targets[id]?.info.pid == pid
    }

    public func isQuarantined(_ id: WindowID) -> Bool {
        targets[id]?.lifecycle == .quarantined
    }

    public mutating func observeSemanticWindow(_ window: WindowInfo) {
        var window = window
        if let existing = targets[window.id] {
            if existing.info.pid != window.pid {
                remove(window.id)
            } else {
                // AX 枚举没有全屏归属。仅在身份不变时沿用上次确认值，直到 Space 查询成功。
                window.isFullscreen = existing.info.isFullscreen
            }
        }

        if targets[window.id] == nil {
            insertionOrder.append(window.id)
            mru.register(window.id)
        }
        targets[window.id] = Target(info: window, lifecycle: .active)
    }

    /// 桌面归属不等于窗口可见。只有实际在屏的证据才能修复隐藏和最小化标记。
    /// 显示信息不能创建窗口、解除隔离或改变 MRU。
    public mutating func observeSurface(
        windowID: WindowID,
        pid: ProcessID,
        isOnScreen: Bool = false,
        isOnCurrentSpace: Bool? = nil,
        isFullscreen: Bool? = nil
    ) {
        guard var target = targets[windowID], target.info.pid == pid, target.lifecycle == .active else { return }
        if isOnScreen {
            target.info.isOnCurrentSpace = true
            target.info.isMinimized = false
            target.info.isHiddenApp = false
        } else if let isOnCurrentSpace {
            target.info.isOnCurrentSpace = isOnCurrentSpace
        }
        if let isFullscreen { target.info.isFullscreen = isFullscreen }
        targets[windowID] = target
    }

    public mutating func applySemanticAudit(
        pid: ProcessID,
        windows: [WindowInfo],
        isComplete: Bool,
        presence: [WindowID: WindowPresence]
    ) {
        var observedIDs: Set<WindowID> = []
        for window in windows where window.pid == pid {
            observedIDs.insert(window.id)
            observeSemanticWindow(window)
        }

        for id in insertionOrder where !observedIDs.contains(id) && targets[id]?.info.pid == pid {
            switch presence[id, default: .unknown] {
            case .present:
                targets[id]?.lifecycle = .active
            case .absent where isComplete:
                if isQuarantined(id) {
                    remove(id)
                } else {
                    targets[id]?.lifecycle = .quarantined
                }
            default:
                break
            }
        }
    }

    public mutating func recordFocus(_ id: WindowID) {
        guard var target = targets[id] else { return }
        target.info.isMinimized = false
        target.info.isHiddenApp = false
        target.info.isOnCurrentSpace = true
        target.lifecycle = .active
        targets[id] = target
        mru.recordFocus(id)
    }

    public mutating func updateMinimized(_ id: WindowID, isMinimized: Bool) {
        guard var target = targets[id] else { return }
        target.info.isMinimized = isMinimized
        targets[id] = target
    }

    public mutating func updateTitle(_ id: WindowID, title: String, pinyin: String?) {
        guard var target = targets[id] else { return }
        target.info.title = title
        target.info.pinyinTitle = pinyin
        targets[id] = target
    }

    public mutating func updateAppHidden(pid: ProcessID, isHidden: Bool) {
        for id in insertionOrder where targets[id]?.info.pid == pid {
            guard var target = targets[id] else { continue }
            target.info.isHiddenApp = isHidden
            targets[id] = target
        }
    }

    public mutating func remove(_ id: WindowID) {
        targets.removeValue(forKey: id)
        insertionOrder.removeAll { $0 == id }
        mru.remove(id)
    }

    public mutating func terminateApp(pid: ProcessID) {
        let ids = insertionOrder.filter { targets[$0]?.info.pid == pid }
        for id in ids {
            remove(id)
        }
    }
}
