import AppKit
import ApplicationServices
import Foundation
import NapoleonCore
import os

/// 每次会话从内存快照生成卡片，搜索和分组只改变展示与选择。
/// 优先用 AX 句柄精确聚焦。跨 Space 缺少句柄时只能尝试激活应用。
///
/// **会话状态**：一次 `hotkeyDidTrigger` → `hotkeyDidCommit`/`hotkeyDidCancel` 之间有效，
/// commit/cancel 都会清空（`resetSessionState()`），下次 trigger 重新建立——不跨会话残留。
///
/// **线程**：`HotkeyManagerDelegate` 协议本身不是 `@MainActor`（`HotkeyManager` 的线程模型
/// 文档保证所有 delegate 回调都经 `DispatchQueue.main.async` 派发），本类型标 `@MainActor`
/// 图内部状态/其它方法方便，但满足协议要求的那几个方法本身声明成 `nonisolated`，函数体内用
/// `MainActor.assumeIsolated { ... }` 把「已知处在主线程」这个事实告诉类型系统——跟旧
/// `AppDelegate` TEMP 接线用的是同一套手法。
@MainActor
final class SwitcherController: HotkeyManagerDelegate {
    private static let logger = Logger(subsystem: "com.napoleon.Napoleon", category: "SwitcherController")

    /// 缩略图抓取尺寸相对卡片缩略图区的倍率。2.5× 是 Phase 5 的既有关系（160×100 → 400×250）：
    /// 覆盖 2× Retina 还留一点余量，不追求恰好命中。
    ///
    /// 做成按当前卡片档位派生（而不是固定 400×250）——「大」档缩略图区 220×138pt，在 2× 屏上需要
    /// 440×276px，固定 400×250 会让图被 `.resizeAspect` 放大约 10%，大档位反而更糊。
    private static let thumbnailCaptureScale: CGFloat = 2.5

    private func thumbnailCaptureSize(for style: SwitcherStyle) -> CGSize {
        CGSize(
            width: style.thumbnailSize.width * Self.thumbnailCaptureScale,
            height: style.thumbnailSize.height * Self.thumbnailCaptureScale
        )
    }

    private let windowStore: WindowStore
    private let thumbnails: ThumbnailService
    private let settings: SettingsStore
    private let overlay: OverlayPanel
    private let cancelHotkeySession: () -> Void
    private let setContextMenuTracking: (Bool) -> Void
    private let recordSearch: (String, [WindowInfo]) -> Void

    // MARK: - Session state（一次 trigger→commit/cancel 有效，见类型头注释）

    private var mode: SwitchMode = .allWindows
    /// trigger 时刻的过滤结果，**不随搜索变化**——`WindowFilter.search` 每次都对这份不变的
    /// 基线重新过滤，而不是对上一次搜索的结果再过滤（否则退格键删不回之前被滤掉的窗口）。
    private var baseFiltered: [WindowInfo] = []
    /// 当前实际显示/参与聚焦判定的列表——trigger 时等于 `baseFiltered`，搜索时替换成
    /// `WindowFilter.search` 的结果。逐窗口/按 App 聚合都以它为输入。
    private var ordered: [WindowInfo] = []
    /// 真正显示和参与选中索引的卡片项。它始终由 `ordered` 和当前聚合设置派生，避免搜索、
    /// 快速切换聚合方式时维护两份列表而发生漂移。
    private var items: [SwitcherItem] {
        let result = SwitcherItem.make(from: ordered, groupByApplication: isApplicationGroupingActive)
        guard isApplicationGroupingActive, !groupPrimaryWindowIDs.isEmpty else { return result }
        return result.map { item in
            guard let selectedWindowID = groupPrimaryWindowIDs[item.id] else { return item }
            return item.selectingWindow(id: selectedWindowID)
        }
    }
    private var selectedWindow: WindowInfo? {
        let current = items
        return current.indices.contains(selection.index) ? current[selection.index].primary : nil
    }

    private var unfilteredSearchCount: Int? {
        guard !query.isEmpty else { return nil }
        if isApplicationGroupingActive {
            return Set(baseFiltered.map(SwitcherApplicationKey.init)).count
        }
        return baseFiltered.count
    }
    private var handles: [WindowID: AXUIElement] = [:]
    private var query = ""
    /// 最近一次 `render(...)` 返回的列数，`hotkeyDidMove` 的 `moveInGrid` 要用；
    /// 面板还没显示过（`shown == false`）时保持 1，让方向键在这之前退化成「单列」导航
    /// （dy 上下移动等价于 next/previous，dx 无效果），不会因为列数未知而崩或乱跳。
    private var columns = 1
    private var selection = SelectionModel(count: 0)
    /// 每个聚合卡片当前放到正面的窗口。key 是组内 MRU 第一扇窗口（稳定卡片 id），value 是
    /// 用户在该组里用 ⌘+` 选中的窗口；松开 Cmd 时 `commitFocus()` 聚焦这个 primary。
    private var groupPrimaryWindowIDs: [WindowID: WindowID] = [:]
    /// 每次会话新建一个实例（不像 `overlay` 跨会话复用）——`SwitcherView` 内部按 WindowID
    /// 复用的 `WindowCardLayer` 池只需要在同一次会话内维持缩略图淡入状态。
    private var switcherView: SwitcherView?
    /// Keep the same grid cell under the pointer as closing windows shrinks the panel.
    private var closeLayoutAnchor: NSPoint?
    private var isTrackingGroupMenu = false
    /// 显示延迟到点前挂起的 `present()` 调用；下一次 trigger、字符输入触发的立即 present、
    /// 或者 commit/cancel 都会 `cancel()` 它，防止过期触发（重复 present 或在会话已经清空后
    /// 把面板重新弹出来）。
    private var pendingShow: DispatchWorkItem?
    /// 面板这次会话是否已经真正显示过——`false` 时 forward/backward/move/deleteChar 只更新
    /// 内部 `selection`，不触碰 UI（还没到显示延迟阈值）；`hotkeyDidReceiveChar` 是唯一在
    /// `false` 时会主动翻成 `true` 的入口（用户开始打字说明想要看到面板）。
    private var shown: Bool { switcherView != nil }
    /// 只允许当前会话的异步抓图更新可见卡片。
    private var sessionToken = 0

    init(
        windowStore: WindowStore,
        thumbnails: ThumbnailService,
        settings: SettingsStore,
        overlay: OverlayPanel,
        cancelHotkeySession: @escaping () -> Void,
        setContextMenuTracking: @escaping (Bool) -> Void,
        recordSearch: @escaping (String, [WindowInfo]) -> Void = { _, _ in }
    ) {
        self.windowStore = windowStore
        self.thumbnails = thumbnails
        self.settings = settings
        self.overlay = overlay
        self.cancelHotkeySession = cancelHotkeySession
        self.setContextMenuTracking = setContextMenuTracking
        self.recordSearch = recordSearch
        overlay.onClickOutside = { [weak self] in
            self?.handleOutsideClick()
        }
    }

    // MARK: - HotkeyManagerDelegate

    nonisolated func hotkeyDidTrigger(_ trigger: HotkeyTrigger) {
        MainActor.assumeIsolated { self.handleTrigger(trigger) }
    }

    nonisolated func hotkeyDidStepForward() {
        MainActor.assumeIsolated { self.handleStepForward() }
    }

    nonisolated func hotkeyDidStepBackward() {
        MainActor.assumeIsolated { self.handleStepBackward() }
    }

    nonisolated func hotkeyDidStepWithinGroup(backward: Bool) {
        MainActor.assumeIsolated { self.handleStepWithinGroup(backward: backward) }
    }

    nonisolated func hotkeyDidReceiveChar(_ s: String) {
        MainActor.assumeIsolated { self.handleReceiveChar(s) }
    }

    nonisolated func hotkeyDidDeleteChar() {
        MainActor.assumeIsolated { self.handleDeleteChar() }
    }

    nonisolated func hotkeyDidMove(dx: Int, dy: Int) {
        MainActor.assumeIsolated { self.handleMove(dx: dx, dy: dy) }
    }

    nonisolated func hotkeyDidCancel() {
        MainActor.assumeIsolated { self.finishSession(focus: false) }
    }

    nonisolated func hotkeyDidCommit() {
        MainActor.assumeIsolated {
            guard !self.isTrackingGroupMenu else { return }
            self.finishSession(focus: true)
        }
    }

    // MARK: - Orchestration (runs on MainActor)

    /// 每次触发（Cmd+Tab / Cmd+`）重新建立本次会话：拍一次 `WindowStore` 快照、按 mode+scope
    /// 过滤、按 MRU 排好序，默认选中「上一个窗口」（index 1，没有上一个就是 0）。**不立即
    /// present**——排一个 `showDelayMs` 之后触发的 `DispatchWorkItem`；如果 commit 在延迟窗口
    /// 内到来（经典快速切换），`finishSession` 会先 `cancel()` 掉它，面板永远不会弹出，直接
    /// 聚焦此刻的 `selection`（此时就是默认的「上一个窗口」）。
    private func handleTrigger(_ trigger: HotkeyTrigger) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        switch trigger {
        case .allWindows:
            mode = .allWindows
        case .currentApp:
            mode = .currentApp(NSWorkspace.shared.frontmostApplication?.windowOwnerPID ?? -1)
        }

        windowStore.onWindowListChange = nil
        closeLayoutAnchor = nil
        sessionToken += 1
        let filtered = filteredSnapshot()
        baseFiltered = filtered
        ordered = filtered
        query = ""
        columns = 1
        switcherView = nil
        groupPrimaryWindowIDs = [:]
        let count = items.count
        selection = SelectionModel(count: count, initial: count > 1 ? 1 : 0)

        let elapsedMs = (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
        Self.logger.info("trigger: \(filtered.count, privacy: .public) windows, mode=\(String(describing: trigger), privacy: .public), prepare_ms=\(elapsedMs, format: .fixed(precision: 3), privacy: .public)")

        pendingShow?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.present() }
        pendingShow = workItem
        let delay = Double(settings.showDelayMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func filteredSnapshot(order: MRUTracker? = nil) -> [WindowInfo] {
        let snapshot = windowStore.snapshot(order: order)
        handles = snapshot.handles
        return WindowFilter.apply(
            snapshot.windows,
            mode: mode,
            scope: settings.scope,
            currentSpaceIsFullscreen: snapshot.currentSpaceIsFullscreen
        )
    }

    private func refreshAfterClose() {
        guard !isTrackingGroupMenu else { return }
        let previousIDs = baseFiltered.map(\.id)
        let updated = filteredSnapshot(order: MRUTracker(order: previousIDs))
        guard updated != baseFiltered else { return }

        let selectedID = selectedWindow?.id
        baseFiltered = updated
        ordered = WindowFilter.search(updated, query: query, includePinyin: settings.pinyinSearchEnabled)
        renderPreservingSelection(selectedID)
        let knownIDs = Set(previousIDs)
        let added = updated.filter { !knownIDs.contains($0.id) }
        if !added.isEmpty {
            fetchThumbnails(for: added, token: sessionToken, captureSize: thumbnailCaptureSize(for: currentStyle()))
        }
    }

    /// 显示延迟到点（或搜索提前触发）时真正显示面板：建 `SwitcherView`、接 hover/click、渲染、
    /// present、再对当前列表异步抓缩略图。会取消任何还没触发的 `pendingShow`——不管这次
    /// `present()` 是由那个 `DispatchWorkItem` 自己触发的（此时 cancel 自身是无害的 no-op），
    /// 还是被 `handleReceiveChar` 提前调用的（这次必须取消，否则延迟到点后那个旧
    /// `DispatchWorkItem` 会再触发一次，重复 present）。
    private func present(_ searchResults: [SwitcherItem]? = nil) {
        pendingShow?.cancel()
        pendingShow = nil

        let style = currentStyle()
        let view = SwitcherView(frame: .zero, style: style)
        view.onHover = { [weak self] index in
            guard let self else { return }
            self.selection.select(index)
            self.switcherView?.updateSelection(self.selection.index, reveal: false)
        }
        if settings.edgeTilingEnabled {
            view.canTile = { [weak self] window in
                !window.isFullscreen && window.pid != NSRunningApplication.ownProcessID && self?.handles[window.id] != nil
            }
        }
        view.onClick = { [weak self, weak view] index, side in
            guard let self, self.shown, self.switcherView === view else { return }
            self.selection.select(index)
            self.cancelHotkeySession()
            self.finishSession(focus: true, tile: side)
        }
        view.onClose = { [weak self, weak view] target in
            guard let self, self.shown, self.switcherView === view else { return }
            self.requestClose([target])
        }
        view.onGroupMenu = { [weak self, weak view] application, name, point in
            guard let self, self.shown, self.switcherView === view else { return }
            self.showGroupMenu(for: application, name: name, at: point)
        }
        view.onToggleGrouping = { [weak self] in
            self?.toggleApplicationGrouping()
        }
        switcherView = view

        render(searchResults ?? items)
        fetchThumbnails(for: ordered, token: sessionToken, captureSize: thumbnailCaptureSize(for: style))
    }

    private func showGroupMenu(for application: SwitcherApplicationKey, name: String, at point: NSPoint) {
        let targets = windowStore.closeTargets(for: application)
        guard !targets.isEmpty else { return }

        let menu = NSMenu()
        let title = String(format: String(localized: "Close all windows of %@ (%ld)"), name, targets.count)
        let item = menu.addItem(withTitle: title, action: #selector(closeGroupFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = targets
        isTrackingGroupMenu = true
        setContextMenuTracking(true)
        defer {
            isTrackingGroupMenu = false
            setContextMenuTracking(false)
            if windowStore.onWindowListChange != nil { refreshAfterClose() }
        }
        overlay.popUpContextMenu(menu, at: point)
    }

    @objc private func closeGroupFromMenu(_ item: NSMenuItem) {
        guard let targets = item.representedObject as? Set<WindowCloseTarget> else { return }
        requestClose(targets)
    }

    private func requestClose(_ targets: Set<WindowCloseTarget>) {
        guard shown else { return }
        closeLayoutAnchor = NSPoint(x: overlay.frame.minX, y: overlay.frame.maxY)
        windowStore.onWindowListChange = { [weak self] in self?.refreshAfterClose() }
        Task { [windowStore] in await windowStore.requestClose(targets) }
    }

    /// 窗口列表、分组或目标屏幕改变时，重新布局并定位面板。
    private func render(_ current: [SwitcherItem]) {
        guard let view = switcherView else { return }
        let layout = view.render(
            items: current,
            unfilteredCount: unfilteredSearchCount,
            selected: selection.index,
            query: query,
            groupingByApplication: isApplicationGroupingActive,
            showsGroupingToggle: mode == .allWindows,
            iconProvider: Self.icon(for:),
            thumbnailProvider: { [thumbnails] id in thumbnails.cached(id) }
        )
        columns = layout.columns
        if overlay.contentView !== view { overlay.contentView = view }
        overlay.present(contentSize: layout.contentSize, placementSize: view.placementSize,
                        on: layout.screen, topLeft: closeLayoutAnchor)
        view.updateCloseButtonUnderPointer()
    }

    private func updateKeyboardSelection() {
        guard let view = switcherView else { return }
        // Moving to another display can change both grid width and backing scale.
        if let screen = overlay.screen, !screen.frame.contains(NSEvent.mouseLocation) {
            render(items)
        } else {
            view.updateSelection(selection.index)
        }
    }

    private func handleStepForward() {
        selection.next()
        updateKeyboardSelection()
    }

    private func handleStepBackward() {
        selection.previous()
        updateKeyboardSelection()
    }

    private func handleStepWithinGroup(backward: Bool) {
        guard isApplicationGroupingActive else { return }
        var currentItems = items
        guard currentItems.indices.contains(selection.index) else { return }

        let current = currentItems[selection.index]
        let next = current.steppingPrimary(backward: backward)
        guard next.primary.id != current.primary.id else { return }

        groupPrimaryWindowIDs[current.id] = next.primary.id
        currentItems[selection.index] = next
        render(currentItems)
    }

    private func handleMove(dx: Int, dy: Int) {
        selection.moveInGrid(dx: dx, dy: dy, columns: columns)
        updateKeyboardSelection()
    }

    /// 搜索：字符追加进 `query`，对不变的 `baseFiltered` 重新 `WindowFilter.search`，替换
    /// `ordered`、重置选中态、重算尺寸/重定位。还没显示过面板时立即 `present()`——用户开始
    /// 打字就是想要看到面板，不用等显示延迟阈值。
    private func handleReceiveChar(_ s: String) {
        query += s
        let results = recomputeSearch()
        if shown {
            render(results)
        } else {
            present(results)
        }
    }

    /// 退格：去掉 `query` 尾字符，重新搜索。跟 forward/backward 同样的「未显示则只更新内部
    /// 状态」原则——不像 `handleReceiveChar` 那样在未显示时强制 present（退格不代表用户开始
    /// 想要面板，只有真正打了字符才代表）。
    private func handleDeleteChar() {
        if !query.isEmpty {
            query.removeLast()
        }
        render(recomputeSearch())
    }

    private func recomputeSearch() -> [SwitcherItem] {
        closeLayoutAnchor = nil
        // 拼音是否参与匹配现读设置——开关下一次按键即生效（见 `WindowFilter.search`）。
        let results = WindowFilter.search(baseFiltered, query: query, includePinyin: settings.pinyinSearchEnabled)
        recordSearch(query, results)
        ordered = results
        groupPrimaryWindowIDs = [:]
        let current = items
        selection.setCount(current.count)
        selection.resetSelection()
        return current
    }

    private func toggleApplicationGrouping() {
        guard mode == .allWindows else { return }
        closeLayoutAnchor = nil
        let selectedID = selectedWindow?.id
        settings.groupWindowsByApplication.toggle()
        groupPrimaryWindowIDs = [:]
        selection.resetSelection()
        renderPreservingSelection(selectedID)
    }

    /// 分组和关窗后尽量保留同一扇窗口。关掉原目标时，setCount 会把旧索引限制在有效范围。
    private func renderPreservingSelection(_ id: WindowID?) {
        var current = items
        selection.setCount(current.count)
        if let id, let index = current.firstIndex(where: { $0.windows.contains { $0.id == id } }) {
            selection.select(index)
            if isApplicationGroupingActive {
                groupPrimaryWindowIDs[current[index].id] = id
                current[index] = current[index].selectingWindow(id: id)
            }
        }
        render(current)
    }

    /// 鼠标点到浮层外：与 Esc 一样立即收起且不聚焦；另外主动结束 tap 线程 session，避免继续
    /// 吞键或在 Cmd 松开时补发一次 commit。
    private func handleOutsideClick() {
        guard !isTrackingGroupMenu else { return }
        cancelHotkeySession()
        finishSession(focus: false)
    }

    /// 只有松开触发键或点击卡片才提交焦点。取消和提交都要清除延迟显示与会话状态。
    private func finishSession(focus: Bool, tile: TileSide? = nil) {
        pendingShow?.cancel()
        pendingShow = nil
        if focus {
            commitFocus(tile: tile)
        }
        overlay.dismiss()
        resetSessionState()
    }

    private func commitFocus(tile: TileSide?) {
        guard let target = selectedWindow else {
            Self.logger.info("commitFocus: no valid selection")
            return
        }

        if let element = handles[target.id] {
            let ok = WindowFocuser.focus(windowID: target.id, element: element, pid: target.pid)
            if ok {
                windowStore.recordCommittedFocus(target.id)
                if let tile, settings.edgeTilingEnabled {
                    windowStore.tileAfterFocus(target, element: element, side: tile,
                                               marginPixels: settings.edgeTilingMarginPixels)
                }
            }
            Self.logger.info("commitFocus: focus(AX) \(target.appName, privacy: .public) ok=\(ok, privacy: .public)")
        } else {
            // 跨 Space/无句柄——已知 v1 局限：多窗口 App 只能到 App 级，不保证精准聚焦那一扇窗口。
            let ok = WindowFocuser.focusApp(pid: target.pid, windowID: target.id)
            if ok { windowStore.recordCommittedActivation(pid: target.pid) }
            Self.logger.info("commitFocus: focusApp(cross-space) \(target.appName, privacy: .public) ok=\(ok, privacy: .public)")
        }
    }

    /// 会话结束（commit/cancel）后的清空——把所有 session-only 状态复位到「没有活跃会话」，
    /// 并让 `sessionToken` 前进一格，使这次会话里还在飞行的 `fetchThumbnails` 异步回调全部
    /// 过期（见该属性文档）。
    private func resetSessionState() {
        windowStore.onWindowListChange = nil
        closeLayoutAnchor = nil
        sessionToken += 1
        mode = .allWindows
        baseFiltered = []
        ordered = []
        handles = [:]
        query = ""
        columns = 1
        selection = SelectionModel(count: 0)
        groupPrimaryWindowIDs = [:]
        switcherView = nil
    }

    /// Deliver each capture directly to its visible card in the originating session.
    private func fetchThumbnails(for windows: [WindowInfo], token: Int, captureSize: CGSize) {
        for window in windows {
            let id = window.id
            Task { [weak self] in
                guard let self, self.sessionToken == token, self.shown else { return }
                guard let image = await self.thumbnails.capture(id, targetSize: captureSize) else { return }
                guard self.sessionToken == token, self.shown else { return }
                self.switcherView?.updateThumbnail(image, for: id)
            }
        }
    }

    private static func icon(for window: WindowInfo) -> NSImage? {
        NSRunningApplication(processIdentifier: window.pid)?.icon
    }

    /// “当前 App 窗口”快捷键必须保持逐窗口；否则同一个 App 聚合后永远只有一项。
    private var isApplicationGroupingActive: Bool {
        mode == .allWindows && settings.groupWindowsByApplication
    }

    /// Task 21：按当前设置现算这次会话的外观参数（卡片尺寸档位、是否显示窗口标题、明暗）。
    /// 每次 `present()` 调用一次——设置改了下一次呼出自然生效，不需要设置→浮层的通知通道。
    ///
    /// `followSystemAppearance == false`（默认）时恒为深色，保持 Phase 5 起真机验证过的观感；
    /// 打开后读 `NSApp.effectiveAppearance` 判断系统当前是深色还是浅色。
    private func currentStyle() -> SwitcherStyle {
        let isDark: Bool
        if settings.followSystemAppearance {
            isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        } else {
            isDark = true
        }
        return SwitcherStyle(
            cardSize: settings.cardSize,
            showsWindowTitle: settings.showWindowTitle,
            isDark: isDark
        )
    }
}
