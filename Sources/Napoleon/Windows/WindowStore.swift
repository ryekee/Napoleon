import AppKit
import ApplicationServices
import CoreGraphics
import NapoleonCore
import ScreenCaptureKit
import os

/// 事件驱动的 Canonical Target Registry。
///
/// AX 是唯一能创建切换目标的语义来源；Window Server、ScreenCaptureKit 与 CGS 只为已知
/// 身份提供展示元数据。创建和销毁使对应 App 的旧枚举失效，标题等变化只保护相关字段。
@MainActor
final class WindowStore {
    private nonisolated static let logger = Logger(
        subsystem: "com.napoleon.Napoleon",
        category: "WindowStore"
    )
    private static let auditDebounceInterval: TimeInterval = 0.2
    private static let healthAuditInterval: TimeInterval = 30

    private static let configureSystemWideMessagingTimeout: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }()

    private struct WindowHandle: @unchecked Sendable {
        let id: WindowID
        let pid: ProcessID
        let element: AXUIElement
    }

    private var registry: CanonicalWindowRegistry
    var onWindowListChange: (() -> Void)?
    private var closeRequestsInFlight: Set<WindowCloseTarget> = []
    private(set) var currentSpaceIsFullscreen = false

    private let enumerator: WindowEnumerator
    private let observer: AXObserverController
    private let screenLister: ScreenWindowLister
    private let resolver: WindowIDResolver
    private let thumbnails: ThumbnailService?
    private let spaceClassifier: SpaceClassifier
    private let includesOtherSpaces: @MainActor () -> Bool

    private var handles: [WindowID: AXUIElement] = [:]
    private var reverse: [AXUIElementKey: WindowID] = [:]
    private var suppressedWindows: [WindowID: WindowEnumerator.SuppressedWindow] = [:]
    private var suppressedReverse: [AXUIElementKey: WindowID] = [:]
    // 后台原生标签仍有有效 AX 句柄和关闭按钮。保留身份与 MRU，暂停作为独立操作目标。
    private var inactiveTabs: Set<WindowCloseTarget> = []
    private var lastFocusedID: WindowID?

    private var lastDesktopSpaceIDs: Set<Int> = []
    /// 非 nil 时，处于全屏 Space 的纯读快照只投影这些已知目标；Registry 本身不被裁剪。
    private var fullscreenEscapeWindowIDs: Set<WindowID>?

    private var environmentEpoch: UInt64 = 0
    private var membershipEpochs: [ProcessID: UInt64] = [:]
    private var pendingAudit: DispatchWorkItem?
    private var healthAuditTimer: Timer?
    /// 非 nil 表示正有一轮审计。只记录等待系统返回期间变化的字段，值仍以 registry 为准。
    private struct AuditChanges {
        var titles: Set<WindowID> = []
        var minimized: Set<WindowID> = []
        var focused: Set<WindowID> = []
        var refreshedHandles: Set<WindowID> = []
        var hidden: Bool?
    }
    private var auditChanges: [ProcessID: AuditChanges]?
    private var auditQueued = false
    private var isStarted = false

    init(
        initialState: WindowState = .init(),
        enumerator: WindowEnumerator = .init(),
        observer: AXObserverController? = nil,
        screenLister: ScreenWindowLister = .init(),
        resolver: WindowIDResolver = .init(),
        thumbnails: ThumbnailService? = nil,
        spaceClassifier: SpaceClassifier = .init(),
        includesOtherSpaces: @escaping @MainActor () -> Bool = { false }
    ) {
        registry = CanonicalWindowRegistry(initialState: initialState)
        self.enumerator = enumerator
        self.observer = observer ?? AXObserverController()
        self.screenLister = screenLister
        self.resolver = resolver
        self.thumbnails = thumbnails
        self.spaceClassifier = spaceClassifier
        self.includesOtherSpaces = includesOtherSpaces
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        _ = Self.configureSystemWideMessagingTimeout

        observer.onNotification = { [weak self] in self?.handle($0) }
        observer.onAppAppeared = { [weak self] pid in
            guard let self else { return }
            self.advanceMembership(pid)
            self.scheduleAudit()
        }
        observer.onAppTerminated = { [weak self] pid in
            self?.removeTerminatedApp(pid)
        }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(handleActiveSpaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppActivated),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppHidden),
            name: NSWorkspace.didHideApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleAppUnhidden),
            name: NSWorkspace.didUnhideApplicationNotification,
            object: nil
        )

        // 先打开事件流，再补冷启动基线，避免审计飞行期间出现事件真空。
        observer.start()
        startHealthAuditTimer()
        Task { [weak self] in await self?.auditNow() }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        environmentEpoch &+= 1

        pendingAudit?.cancel()
        pendingAudit = nil
        healthAuditTimer?.invalidate()
        healthAuditTimer = nil
        auditQueued = false

        observer.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        // 撤权期间暂停观察，保留注册表与配对的 AX 句柄。重新授权后的首次审计
        // 必须能核实跨桌面窗口是否仍存活，否则关闭的窗口会永久停留在“未知”状态。
        suppressedWindows.removeAll()
        suppressedReverse.removeAll()
    }

    /// 热键路径只读取内存快照；不枚举、不对账、不修剪，也不改变 MRU。
    func snapshot(order: MRUTracker? = nil) -> (windows: [WindowInfo], handles: [WindowID: AXUIElement], currentSpaceIsFullscreen: Bool) {
        var windows = order.map { $0.ordered(registry.state.windows) } ?? registry.windowsInFocusOrder
        if !inactiveTabs.isEmpty {
            windows.removeAll { inactiveTabs.contains(WindowCloseTarget($0)) }
        }
        if let allowed = fullscreenEscapeWindowIDs, !includesOtherSpaces() {
            windows.removeAll { !$0.isOnCurrentSpace && !$0.isFullscreen && !allowed.contains($0.id) }
        }
        return (windows, handles, currentSpaceIsFullscreen)
    }

    func diagnosticState() -> WindowState { registry.state }

    func requestRefresh() {
        environmentEpoch &+= 1
        scheduleAudit()
    }

    func closeTargets(for application: SwitcherApplicationKey) -> Set<WindowCloseTarget> {
        WindowCloseTarget.snapshot(for: application, in: registry.allWindows).subtracting(inactiveTabs)
    }

    func requestClose(_ targets: Set<WindowCloseTarget>) async {
        // 菜单打开后，原来的独立窗口也可能已成为后台标签。
        let pending = targets.subtracting(inactiveTabs).subtracting(closeRequestsInFlight)
        guard !pending.isEmpty else { return }
        closeRequestsInFlight.formUnion(pending)
        defer { closeRequestsInFlight.subtract(pending) }
        let windows = registry.allWindows.filter { pending.contains(WindowCloseTarget($0)) }
        var external: [WindowHandle] = []
        var requested = 0
        for window in windows {
            if window.pid == NSRunningApplication.ownProcessID {
                guard let local = NSApp.window(withWindowNumber: Int(window.id)),
                      local.standardWindowButton(.closeButton)?.isEnabled == true else { continue }
                local.performClose(nil)
                requested += 1
            } else if let element = handles[window.id] {
                external.append(WindowHandle(id: window.id, pid: window.pid, element: element))
            }
        }
        requested += await Self.pressCloseButtons(external, resolver: resolver)
        if requested < windows.count || windows.isEmpty {
            Self.logger.notice("close requests delivered: \(requested)/\(windows.count)")
            NSSound.beep()
        }
        // AXPress can open a save sheet. Only destruction events or an audit can remove a window.
        requestRefresh()
    }

    private nonisolated static func pressCloseButtons(_ windows: [WindowHandle], resolver: WindowIDResolver) async -> Int {
        var requested = 0
        for window in windows {
            var value: CFTypeRef?
            guard resolver.windowID(for: window.element) == window.id,
                  AXUIElementCopyAttributeValue(window.element, kAXCloseButtonAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            let button = value as! AXUIElement // CF type checked above
            if AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
                requested += 1
            }
        }
        return requested
    }

    /// 激活和解除最小化后再调整，不能把没有精确句柄的应用级激活误当成目标窗口。
    func tileAfterFocus(_ target: WindowInfo, element: AXUIElement, side: TileSide, marginPixels: Int) {
        let window = WindowHandle(id: target.id, pid: target.pid, element: element)
        Task { [weak self] in
            if target.isMinimized {
                try? await Task.sleep(for: .milliseconds(180))
            }
            guard let self, let live = registry.window(window.id), live.pid == window.pid,
                  !live.isFullscreen, !inactiveTabs.contains(WindowCloseTarget(live)),
                  let handle = handles[window.id], CFEqual(handle, window.element) else { return }
            await Self.tile(window, resolver: resolver, side: side, marginPixels: marginPixels,
                            screens: TilingScreen.current)
        }
    }

    private nonisolated static func tile(_ window: WindowHandle, resolver: WindowIDResolver,
                                         side: TileSide, marginPixels: Int, screens: [TilingScreen]) async {
        var pid: pid_t = 0
        guard window.pid != getpid(), AXUIElementGetPid(window.element, &pid) == .success, pid == window.pid,
              resolver.windowID(for: window.element) == window.id else { return }
        let tiler = WindowTiler(element: window.element)
        if !tiler.apply(side: side, marginPixels: marginPixels, screens: screens) {
            logger.debug("Window did not accept half-screen placement")
        }
    }

    func forget(windowID id: WindowID) {
        guard registry.window(id) != nil || handles[id] != nil else { return }
        if let pid = registry.window(id)?.pid { advanceMembership(pid) }
        registry.remove(id)
        removeHandle(id)
        onWindowListChange?()
    }

    /// 精确窗口聚焦已经成功时立即提交 MRU，不依赖稍后是否送达 App 激活通知。
    func recordCommittedFocus(_ id: WindowID) {
        guard let window = registry.window(id) else { return }
        recordFocus(window)
    }

    /// 没有句柄时只接受 App 激活后的精确 AX 焦点；读不到就等待通知/审计，绝不猜窗口。
    func recordCommittedActivation(pid: ProcessID) {
        _ = repairFocusedWindow(pid: pid)
        scheduleAudit()
    }

    isolated deinit {
        stop()
    }

    // MARK: - Audit

    private func startHealthAuditTimer() {
        let timer = Timer(timeInterval: Self.healthAuditInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleAudit() }
        }
        healthAuditTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func scheduleAudit() {
        guard isStarted else { return }
        pendingAudit?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.pendingAudit = nil
                await self?.auditNow()
            }
        }
        pendingAudit = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.auditDebounceInterval,
            execute: item
        )
    }

    func beginAudit() -> Bool {
        guard auditChanges == nil else {
            auditQueued = true
            return false
        }
        auditChanges = [:]
        return true
    }

    func finishAudit() {
        auditChanges = nil
        if auditQueued, isStarted {
            auditQueued = false
            Task { @MainActor [weak self] in await self?.auditNow() }
        }
    }

    private func auditNow() async {
        guard isStarted, beginAudit() else { return }
        defer { finishAudit() }

        let capturedEnvironmentEpoch = environmentEpoch
        let capturedMembershipEpochs = membershipEpochs
        let knownWindows = Dictionary(
            uniqueKeysWithValues: registry.allWindows.map { ($0.id, $0.pid) }
        )
        let handleProbes = handles.compactMap { id, element -> WindowHandle? in
            guard let pid = knownWindows[id] else { return nil }
            return WindowHandle(id: id, pid: pid, element: element)
        }
        async let axTask = enumerator.enumerateAll(knownPIDs: Set(knownWindows.values))
        async let contentTask = Self.fetchShareableContent()
        async let livenessTask = Self.probeWindowLiveness(handleProbes)
        let (axResult, content, liveness) = await (axTask, contentTask, livenessTask)

        guard isStarted else { return }
        guard Self.auditResultIsCurrent(
            capturedEnvironment: capturedEnvironmentEpoch,
            currentEnvironment: environmentEpoch,
            capturedPID: 0,
            currentPID: 0
        ) else {
            auditQueued = true
            return
        }

        if let content {
            thumbnails?.setShareableContent(content)
        }
        let screenWindows = content.map(screenLister.windows(from:)) ?? []
        let hasTopology = spaceClassifier.refresh()
        let restrictToPreviousDesktop = hasTopology ? updateDesktopHistory() : false

        let spaceIDs = SpaceClassifier.queryForAudit(spaceClassifier.spaceIDs)
        func membership(_ id: WindowID) -> SpaceClassifier.Membership? {
            guard hasTopology else { return nil }
            return spaceClassifier.membership(spaceIDs: spaceIDs(id), previousDesktops: lastDesktopSpaceIDs)
        }
        var presence = WindowLayerSnapshot.presence(
            layerSnapshot: axResult.windowLayerSnapshot,
            knownWindows: knownWindows,
            liveness: liveness
        )
        for var result in axResult.appResults.sorted(by: { $0.pid < $1.pid }) {
            guard Self.auditResultIsCurrent(
                capturedEnvironment: capturedEnvironmentEpoch,
                currentEnvironment: environmentEpoch,
                capturedPID: capturedMembershipEpochs[result.pid, default: 0],
                currentPID: membershipEpochs[result.pid, default: 0]
            ) else {
                auditQueued = true
                continue
            }
            observer.registerApp(pid: result.pid)
            result.includeOtherSpaceMainWindow(layerSnapshot: axResult.windowLayerSnapshot, membership: membership)
            apply(result, presence: &presence) { id in
                hasTopology && axResult.windowLayerSnapshot?.switchableWindows[id] == result.pid
                    && spaceIDs(id)?.isEmpty == true
            }
        }

        // 没有该 App 的枚举结果不等于它交回了一份完整的空列表。进程退出另有确证路径。
        recoverStrongSurfaceTargets(
            screenWindows: screenWindows,
            layerSnapshot: axResult.windowLayerSnapshot,
            capturedMembershipEpochs: capturedMembershipEpochs,
            spaceIDs: spaceIDs
        )
        applySurfaceMetadata(
            layerSnapshot: axResult.windowLayerSnapshot,
            screenWindows: screenWindows,
            presence: presence,
            capturedMembershipEpochs: capturedMembershipEpochs,
            restrictToPreviousDesktop: restrictToPreviousDesktop,
            membership: membership
        )
        pruneTerminatedTargets()
        trimMappingsToRegistry()

        if let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.canOwnApplicationWindows,
           let pid = frontmost.windowOwnerPID {
            _ = repairFocusedWindow(pid: pid, app: frontmost)
        }
        onWindowListChange?()
    }

    /// 只在取得完整拓扑后调用。返回是否有可供全屏切回的桌面，开关留给 snapshot() 实时判断。
    func updateDesktopHistory() -> Bool {
        currentSpaceIsFullscreen = spaceClassifier.currentSpaceIsFullscreen
        if !currentSpaceIsFullscreen {
            lastDesktopSpaceIDs = spaceClassifier.currentSpaceIDs
            return false
        }
        return !lastDesktopSpaceIDs.isDisjoint(with: spaceClassifier.allSpaceIDs)
    }

    func apply(
        _ result: WindowEnumerator.AppEnumerationResult,
        presence: inout [WindowID: WindowPresence],
        unassigned: (WindowID) -> Bool = { _ in false }
    ) {
        if result.suppressionIsComplete {
            removeSuppressedWindows(pid: result.pid)
        }
        for suppressed in result.suppressedWindows {
            registerSuppressed(suppressed)
        }

        let changes = auditChanges?[result.pid]
        if let changes {
            // 事件晚于探测起点，该窗口这轮不能贡献负面证据。
            for id in changes.titles.union(changes.minimized).union(changes.focused) where presence[id] == .absent {
                presence.removeValue(forKey: id)
            }
        }
        let isHidden = changes?.hidden ?? NSRunningApplication(processIdentifier: result.pid)?.isHidden
        let windows = result.windows.compactMap { window -> WindowInfo? in
            // 不完整枚举仍沿用已确认的父子关系，同一身份不能同时是独立窗口和附属对话框。
            guard suppressedWindows[window.id]?.pid != result.pid else { return nil }
            var window = window
            if let changes, let current = registry.window(window.id), current.pid == result.pid {
                if changes.titles.contains(window.id) {
                    window.title = current.title
                    window.pinyinTitle = current.pinyinTitle
                }
                if changes.minimized.contains(window.id) || changes.focused.contains(window.id) {
                    window.isMinimized = current.isMinimized
                }
            }
            if let isHidden { window.isHiddenApp = isHidden }
            return window
        }
        registry.applySemanticAudit(
            pid: result.pid,
            windows: windows,
            isComplete: result.semanticIsComplete,
            presence: presence
        )
        if let isHidden {
            registry.updateAppHidden(pid: result.pid, isHidden: isHidden)
        }

        // 空的 Space 列表只在同一 App 有原生标签、完整 AX 列表漏列且旧句柄仍有效时才有意义。
        // 未取得桌面信息不会更改判定。在屏或重新分配到某个桌面时由 applySurfaceMetadata 恢复。
        if result.semanticIsComplete, !result.tabbedWindowIDs.isEmpty {
            let listed = Set(windows.map(\.id))
            for window in registry.allWindows where window.pid == result.pid {
                let id = window.id
                guard !listed.contains(id), presence[id] == .present, !window.isHiddenApp, !window.isMinimized,
                      changes?.titles.contains(id) != true,
                      changes?.focused.contains(id) != true, changes?.minimized.contains(id) != true,
                      changes?.hidden == nil, unassigned(id) else { continue }
                inactiveTabs.insert(WindowCloseTarget(window))
            }
        }

        for window in windows {
            inactiveTabs.remove(WindowCloseTarget(window))
            // 旧句柄或旧进程的探测不能阻止本轮 AX 新确认的窗口获取展示信息。
            if presence[window.id] == .absent { presence.removeValue(forKey: window.id) }
            guard changes?.refreshedHandles.contains(window.id) != true,
                  let element = result.handles[window.id] else { continue }
            registerHandle(element, for: window.id)
        }
    }

    /// 只投影已知身份。一次 Space 查询失败时放行该窗口，不用否定值收窄列表。
    func applySurfaceMetadata(
        layerSnapshot: WindowLayerSnapshot?,
        screenWindows: [ScreenWindow],
        presence: [WindowID: WindowPresence],
        capturedMembershipEpochs: [ProcessID: UInt64],
        restrictToPreviousDesktop: Bool,
        membership: (WindowID) -> SpaceClassifier.Membership?
    ) {
        var onScreenIDs = Set<WindowID>()
        for window in screenWindows where window.isOnScreen && registry.contains(window.windowID, pid: window.pid) {
            onScreenIDs.insert(window.windowID)
        }
        var allowed: Set<WindowID>? = restrictToPreviousDesktop ? [] : nil
        for window in registry.allWindows {
            let id = window.id, pid = window.pid
            guard capturedMembershipEpochs[pid, default: 0] == membershipEpochs[pid, default: 0],
                  presence[id] != .absent, !registry.isQuarantined(id) else {
                allowed?.insert(id)
                continue
            }
            let location = membership(id)
            let onScreen = onScreenIDs.contains(id) || (layerSnapshot?.switchableWindows[id] == pid
                && layerSnapshot?.onScreenWindowIDs.contains(id) == true)
            if onScreen || location != nil { inactiveTabs.remove(WindowCloseTarget(window)) }
            let changes = auditChanges?[pid]
            let canRepairVisibility = changes?.minimized.contains(id) != true && changes?.hidden != true
            registry.observeSurface(
                windowID: id, pid: pid, isOnScreen: onScreen && canRepairVisibility,
                isOnCurrentSpace: changes?.focused.contains(id) == true ? true : location?.current,
                isFullscreen: location?.fullscreen
            )
            if location?.onPreviousDesktop != false { allowed?.insert(id) }
        }
        fullscreenEscapeWindowIDs = allowed
    }

    private func recoverStrongSurfaceTargets(
        screenWindows: [ScreenWindow],
        layerSnapshot: WindowLayerSnapshot?,
        capturedMembershipEpochs: [ProcessID: UInt64],
        spaceIDs: (WindowID) -> [Int]?
    ) {
        let candidates = Self.strongSurfaceCandidates(
            screenWindows: screenWindows,
            layerSnapshot: layerSnapshot,
            knownWindowIDs: registry.allWindowIDs,
            suppressedWindowIDs: Set(suppressedWindows.keys),
            spaceIDs: spaceIDs
        )

        for candidate in candidates {
            guard capturedMembershipEpochs[candidate.pid, default: 0] == membershipEpochs[candidate.pid, default: 0]
            else { continue }
            guard let element = resolver.recoverWindowElement(
                windowID: candidate.windowID,
                pid: candidate.pid,
                frame: candidate.frame
            ),
            let app = NSRunningApplication(processIdentifier: candidate.pid),
            app.canOwnApplicationWindows,
            let result = enumerator.windowInfo(
                for: enumerator.inspect(element),
                pid: candidate.pid,
                appName: candidate.appName,
                appBundleID: candidate.appBundleID,
                isHiddenApp: app.isHidden,
                windowLayerSnapshot: layerSnapshot
            ),
            result.id == candidate.windowID else { continue }

            registry.observeSemanticWindow(result)
            registerHandle(element, for: result.id)
            Self.logger.notice(
                "recovered omitted AX window id=\(result.id, privacy: .public) pid=\(candidate.pid, privacy: .public)"
            )
        }
    }

    nonisolated static func strongSurfaceCandidates(
        screenWindows: [ScreenWindow],
        layerSnapshot: WindowLayerSnapshot?,
        knownWindowIDs: Set<WindowID>,
        suppressedWindowIDs: Set<WindowID>,
        spaceIDs: (WindowID) -> [Int]?
    ) -> [ScreenWindow] {
        guard let layerSnapshot else { return [] }
        return screenWindows.filter { window in
            !knownWindowIDs.contains(window.windowID)
                && !suppressedWindowIDs.contains(window.windowID)
                && window.isOnScreen
                && layerSnapshot.onScreenWindowIDs.contains(window.windowID)
                && layerSnapshot.switchableWindows[window.windowID] == window.pid
                && spaceIDs(window.windowID)?.isEmpty == false
        }
    }

    private func pruneTerminatedTargets() {
        observer.pruneTerminatedApplications()
        let deadPIDs = Set(registry.allWindows.map(\.pid))
            .filter { WindowApplicationIdentity.isConfirmedTerminated($0) }
        for pid in deadPIDs {
            Self.logger.notice("removing targets for terminated pid=\(pid, privacy: .public)")
            observer.forgetTerminatedApp(pid)
            removeTerminatedApp(pid)
        }
    }

    private nonisolated static func fetchShareableContent() async -> SCShareableContent? {
        guard CGPreflightScreenCaptureAccess() else {
            Self.logger.warning("screen recording not granted — surface metadata unavailable")
            return nil
        }
        do {
            return try await SCShareableContent.current
        } catch {
            Self.logger.error("SCShareableContent.current failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private nonisolated static func probeWindowLiveness(
        _ probes: [WindowHandle]
    ) async -> [WindowID: WindowPresence] {
        await withTaskGroup(of: (WindowID, WindowPresence).self) { group in
            for probe in probes {
                group.addTask {
                    guard probe.pid != NSRunningApplication.ownProcessID else {
                        return (probe.id, .unknown)
                    }
                    AXUIElementSetMessagingTimeout(probe.element, 0.5)
                    var role: CFTypeRef?
                    let error = AXUIElementCopyAttributeValue(
                        probe.element,
                        kAXRoleAttribute as CFString,
                        &role
                    )
                    switch error {
                    case .success:
                        return (probe.id, .present)
                    case .invalidUIElement:
                        return (probe.id, .absent)
                    default:
                        return (probe.id, .unknown)
                    }
                }
            }

            var result: [WindowID: WindowPresence] = [:]
            for await (id, liveness) in group {
                result[id] = liveness
            }
            return result
        }
    }

    // MARK: - AX events

    private func handle(_ notification: AXWindowNotification) {
        switch notification {
        case .windowCreated(let pid, let element):
            advanceMembership(pid)
            handleWindowCreated(pid: pid, element: element)
            onWindowListChange?()

        case .windowDestroyed(let pid, let element):
            advanceMembership(pid)
            handleWindowDestroyed(element: element)
            if inactiveTabs.contains(where: { $0.pid == pid }) { scheduleAudit() }

        case .minimizedChanged(let pid, let element, let isMinimized):
            guard let id = canonicalWindowID(for: element, pid: pid) else { return }
            recordMinimized(id, isMinimized: isMinimized)

        case .titleChanged(let pid, let element):
            guard let id = canonicalWindowID(for: element, pid: pid) else { return }
            guard let title = WindowEnumerator.stringAttribute(element, kAXTitleAttribute) else { return }
            recordTitle(id, title: title)

        case .focusedWindowChanged(let pid, let element):
            // 关闭所选标签时，系统有时只通知同一 App 中另一扇窗口获得焦点。
            if inactiveTabs.contains(where: { $0.pid == pid }) { scheduleAudit() }
            guard let element else { return }
            _ = acceptFocusedElement(element, pid: pid)
        }
    }

    func recordTitle(_ id: WindowID, title: String) {
        guard let pid = registry.window(id)?.pid else { return }
        auditChanges?[pid, default: .init()].titles.insert(id)
        let pinyin = enumerator.pinyinEnabled ? PinyinTransformer.pinyin(for: title) : nil
        registry.updateTitle(id, title: title, pinyin: pinyin)
    }

    func recordMinimized(_ id: WindowID, isMinimized: Bool) {
        guard let pid = registry.window(id)?.pid else { return }
        auditChanges?[pid, default: .init()].minimized.insert(id)
        registry.updateMinimized(id, isMinimized: isMinimized)
        // 同一 App 内手动恢复时，焦点通知可能先到且没有 App 激活事件。用实际前台窗口校准顺序。
        if !isMinimized { scheduleAudit() }
    }

    func recordHidden(pid: ProcessID, isHidden: Bool) {
        auditChanges?[pid, default: .init()].hidden = isHidden
        registry.updateAppHidden(pid: pid, isHidden: isHidden)
    }

    private func handleWindowCreated(pid: ProcessID, element: AXUIElement) {
        guard let app = NSRunningApplication(processIdentifier: pid), app.canOwnApplicationWindows else { return }
        let candidate = enumerator.inspect(element)
        if let suppressed = enumerator.suppressedWindow(
            for: candidate,
            pid: pid,
            ownerCandidateIDs: registry.allWindows.filter { $0.pid == pid }.map(\.id)
        ) {
            registerSuppressed(suppressed)
            return
        }
        guard let result = enumerator.windowInfo(
            for: candidate,
            pid: pid,
            appName: app.localizedName ?? "",
            appBundleID: app.bundleIdentifier,
            isHiddenApp: app.isHidden
        ) else { return }
        // 新标签与新窗口共享创建通知。只有同进程还有其它目标时才需核对它们的归属。
        if registry.allWindows.contains(where: { $0.pid == pid && $0.id != result.id }) { scheduleAudit() }
        registry.observeSemanticWindow(result)
        inactiveTabs.remove(WindowCloseTarget(result))
        registerHandle(element, for: result.id)
    }

    private func handleWindowDestroyed(element: AXUIElement) {
        let key = AXUIElementKey(element: element)
        if let id = suppressedReverse.removeValue(forKey: key) {
            suppressedWindows.removeValue(forKey: id)
            return
        }
        guard let id = reverse[key] else {
            scheduleAudit()
            return
        }
        registry.remove(id)
        removeHandle(id)
        onWindowListChange?()
    }

    func reduceFocusChange(to id: WindowID, verifiedElement: AXUIElement? = nil) {
        guard let window = registry.window(id) else { return }
        let pid = window.pid
        if let verifiedElement {
            registerHandle(verifiedElement, for: id)
            auditChanges?[pid, default: .init()].refreshedHandles.insert(id)
        }
        // 后台 App 也会发内部焦点通知。它不能证明窗口已恢复，或用户已切换到该桌面。
        guard !window.isHiddenApp, !window.isMinimized, auditChanges?[pid]?.hidden != true else { return }
        recordFocus(window)
    }

    private func recordFocus(_ window: WindowInfo) {
        let id = window.id
        if inactiveTabs.remove(WindowCloseTarget(window)) != nil { scheduleAudit() }
        if let previous = lastFocusedID,
           previous != id,
           registry.window(previous) != nil {
            thumbnails?.schedulePrewarm(previous)
        }
        lastFocusedID = id
        auditChanges?[window.pid, default: .init()].focused.insert(id)
        registry.recordFocus(id)
    }

    @objc private func handleActiveSpaceChanged(_ notification: Notification) {
        environmentEpoch &+= 1
        observer.reRegisterExistingWindows()
        scheduleAudit()
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.canOwnApplicationWindows else { return }
        guard let pid = app.windowOwnerPID else { return }
        _ = repairFocusedWindow(pid: pid, app: app)
        scheduleAudit()
    }

    @objc private func handleAppHidden(_ notification: Notification) {
        updateHidden(notification, isHidden: true)
    }

    @objc private func handleAppUnhidden(_ notification: Notification) {
        updateHidden(notification, isHidden: false)
    }

    private func updateHidden(_ notification: Notification, isHidden: Bool) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        guard let pid = app.windowOwnerPID else { return }
        recordHidden(pid: pid, isHidden: isHidden)
    }

    private func repairFocusedWindow(pid: ProcessID, app: NSRunningApplication? = nil) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            axApp,
            kAXFocusedWindowAttribute as CFString,
            &focusedRef
        ) == .success,
        let focusedRef,
        CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else { return false }

        let element = focusedRef as! AXUIElement // swiftlint:disable:this force_cast -- CF type checked above
        return acceptFocusedElement(element, pid: pid, app: app)
    }

    func acceptFocusedElement(
        _ element: AXUIElement,
        pid: ProcessID,
        app suppliedApp: NSRunningApplication? = nil
    ) -> Bool {
        if let id = canonicalWindowID(for: element, pid: pid) {
            reduceFocusChange(to: id, verifiedElement: resolver.windowID(for: element) == id ? element : nil)
            return true
        }

        let candidate = enumerator.inspect(element)
        if let suppressed = enumerator.suppressedWindow(
            for: candidate,
            pid: pid,
            ownerCandidateIDs: registry.allWindows.filter { $0.pid == pid }.map(\.id)
        ) {
            advanceMembership(pid)
            registerSuppressed(suppressed)
            guard registry.contains(suppressed.ownerID, pid: pid) else { return false }
            reduceFocusChange(to: suppressed.ownerID)
            return true
        }

        guard let app = suppliedApp ?? NSRunningApplication(processIdentifier: pid), app.canOwnApplicationWindows else {
            return false
        }
        guard let result = enumerator.windowInfo(
            for: candidate,
            pid: pid,
            appName: app.localizedName ?? "",
            appBundleID: app.bundleIdentifier,
            isHiddenApp: app.isHidden
        ) else { return false }

        advanceMembership(pid)
        registry.observeSemanticWindow(result)
        reduceFocusChange(to: result.id, verifiedElement: element)
        return true
    }

    private func removeTerminatedApp(_ pid: ProcessID) {
        advanceMembership(pid)
        registry.terminateApp(pid: pid)
        removeSuppressedWindows(pid: pid)
        trimMappingsToRegistry()
        onWindowListChange?()
    }

    // MARK: - Identity and handle maps

    private func advanceMembership(_ pid: ProcessID) {
        membershipEpochs[pid, default: 0] &+= 1
    }

    private func registerHandle(_ element: AXUIElement, for id: WindowID) {
        if let pid = registry.window(id)?.pid {
            observer.registerWindow(element, pid: pid)
        }
        removeHandle(id)
        handles[id] = element
        reverse[AXUIElementKey(element: element)] = id
    }

    private func removeHandle(_ id: WindowID) {
        guard let element = handles.removeValue(forKey: id) else { return }
        reverse.removeValue(forKey: AXUIElementKey(element: element))
    }

    private func registerSuppressed(_ window: WindowEnumerator.SuppressedWindow) {
        if let old = suppressedWindows[window.id] {
            suppressedReverse.removeValue(forKey: AXUIElementKey(element: old.element))
        }
        suppressedWindows[window.id] = window
        suppressedReverse[AXUIElementKey(element: window.element)] = window.id
        registry.remove(window.id)
        removeHandle(window.id)
    }

    private func removeSuppressedWindows(pid: ProcessID) {
        let ids = suppressedWindows.compactMap { $0.value.pid == pid ? $0.key : nil }
        for id in ids {
            guard let target = suppressedWindows.removeValue(forKey: id) else { continue }
            suppressedReverse.removeValue(forKey: AXUIElementKey(element: target.element))
        }
    }

    private func trimMappingsToRegistry() {
        if !inactiveTabs.isEmpty {
            inactiveTabs = inactiveTabs.filter { registry.contains($0.id, pid: $0.pid) }
        }
        let validIDs = registry.allWindowIDs
        let staleHandleIDs = handles.keys.filter { !validIDs.contains($0) }
        for id in staleHandleIDs {
            removeHandle(id)
        }
        if let lastFocusedID, !validIDs.contains(lastFocusedID) {
            self.lastFocusedID = nil
        }
    }

    private func canonicalWindowID(for element: AXUIElement, pid: ProcessID) -> WindowID? {
        let key = AXUIElementKey(element: element)
        if let id = reverse[key], registry.contains(id, pid: pid) { return id }
        if let sheetID = suppressedReverse[key],
           let owner = Self.suppressedOwner(suppressedWindows[sheetID], pid: pid, in: registry) {
            return owner
        }
        guard let resolvedID = resolver.windowID(for: element) else { return nil }
        if registry.contains(resolvedID, pid: pid) { return resolvedID }
        return Self.suppressedOwner(suppressedWindows[resolvedID], pid: pid, in: registry)
    }

    nonisolated static func suppressedOwner(
        _ sheet: WindowEnumerator.SuppressedWindow?,
        pid: ProcessID,
        in registry: CanonicalWindowRegistry
    ) -> WindowID? {
        guard let sheet, sheet.pid == pid, registry.contains(sheet.ownerID, pid: pid) else { return nil }
        return sheet.ownerID
    }

    nonisolated static func auditResultIsCurrent(
        capturedEnvironment: UInt64,
        currentEnvironment: UInt64,
        capturedPID: UInt64,
        currentPID: UInt64
    ) -> Bool {
        capturedEnvironment == currentEnvironment && capturedPID == currentPID
    }
}
