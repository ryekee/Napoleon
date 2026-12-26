import AppKit
import ApplicationServices
import CoreGraphics
import NapoleonCore
import os

/// 并发枚举当前所有「常规」App 的窗口，产出 `[WindowInfo]` + `[WindowID: AXUIElement]`
/// 句柄映射（句柄留给之后的 WindowFocuser 用来聚焦）。
///
/// **并发模型**：先在调用方线程把 `NSRunningApplication` 快照成纯值类型
/// （`AppSnapshot`：pid/appName/bundleID/isHidden，全是 Sendable 原始类型），再用
/// `withTaskGroup` 给每个 App 起一个子任务。每个子任务内部独立完成该 App 的全部
/// AX 同步调用（`AXUIElementCreateApplication` → 设 messaging timeout → 读
/// `kAXWindowsAttribute` → 逐窗口读属性），不与其它子任务共享任何可变状态，天然
/// 按 App 隔离失败——一个 App 卡死/抛错，只让它自己那个子任务返回空结果（顶多拖到
/// messaging timeout 到点），不阻塞、不影响其它 App 的子任务并发执行。
///
/// **防卡死**：AX 读取是同步 mach IPC，目标 App 卡死/无响应时默认 ~6s 超时会拖垮
/// 整个枚举。所以每个 App 的 `AXUIElement`（App 本身）在读取任何属性之前，第一步
/// 就调用 `AXUIElementSetMessagingTimeout(axApp, 0.5)`——0.5s 对正常响应的 App 完全
/// 够用，又保证单个卡死 App 最多拖 0.5s。
///
/// **Sendable 处理**：`AXUIElement`（底层是 `CFTypeRef`）本身不满足 `Sendable`。
/// 子任务的返回值内部带着 `[WindowID: AXUIElement]` 句柄映射要跨任务边界传回调用
/// 方，这里用 `AppEnumerationResult: @unchecked Sendable` 包一层——之所以标 unchecked
/// 而不是硬凑 checked conformance：这批 AX 句柄在子任务内部构造完毕后才整体返回，
/// 期间没有真正意义上的跨线程并发写入同一份可变状态（每个子任务只写自己的局部
/// 变量），而 ApplicationServices 框架本身允许在非创建线程上持有/使用 AXUIElement
/// 发起后续 AX 调用（`WindowFocuser` 后续就是从主线程用这些句柄发起 focus 调用），
/// 所以 `@unchecked` 在这里是「已核实安全」的如实标注，不是绕开检查的偷懒写法。
/// `WindowIDResolver`（Task 10）改为显式 `Sendable`——它没有任何实例存储属性
/// （只有一个 `static let` 缓存的 dlsym 探测结果），符合 `final class` 显式
/// （非 unchecked）`Sendable` conformance 的编译器验证条件，这样子任务闭包捕获它
/// 时不需要再包一层。
final class WindowEnumerator: Sendable {
    private static let logger = Logger(subsystem: "com.napoleon.Napoleon", category: "WindowEnumerator")

    private let resolver: WindowIDResolver
    /// internal（非 private）：Task 12b `WindowStore.handleTitleChanged` 需要读这个开关，
    /// 让 `.titleChanged` 事件的 pinyin 计算跟 `windowInfo(for:...)`/`enumerateAll` 用同一份
    /// 判断，行为不因走的是全量枚举还是 AX 通知增量更新而不一致。
    let pinyinEnabled: Bool

    init(resolver: WindowIDResolver = WindowIDResolver(), pinyinEnabled: Bool = true) {
        self.resolver = resolver
        self.pinyinEnabled = pinyinEnabled
    }

    /// 全量枚举。后台并发执行，返回窗口列表 + AXUIElement 句柄映射（按 WindowID）。
    func enumerateAll(knownPIDs: Set<ProcessID> = []) async -> EnumerationResult {
        let owners = WindowApplicationIdentity.ownerPIDs()
        let snapshots = Self.snapshotRunningApplications(windowOwners: owners)
        // 复用进程枚举的窗口归属快照，避免为没有窗口的后台服务探测主窗口。
        let unregisteredOwners = owners.subtracting(knownPIDs)
        var appResults: [AppEnumerationResult] = []

        // 捕获 self（Sendable，无可变状态）而不是像早前版本那样把 resolver/pinyinEnabled
        // 拆成局部变量传入——这样每个子任务都走 `windowInfo(for:pid:appName:appBundleID:
        // isHiddenApp:)` 这同一条对外公开的单窗口构造路径，跟 Task 12b `WindowStore` 的
        // `.windowCreated` 事件处理共用同一份 AX 读取/过滤逻辑，不重复实现。
        await withTaskGroup(of: AppEnumerationResult.self) { group in
            for snapshot in snapshots {
                group.addTask {
                    self.enumerateWindows(of: snapshot, probeMainWindow: unregisteredOwners.contains(snapshot.pid))
                }
            }

            for await result in group {
                appResults.append(result)
            }
        }

        // AX subrole 不足以识别 Electron/Chromium 的无边框浮动窗；全部 AX 枚举完成后只读
        // 一次窗口服务器，既统一做 layer 过滤，也把同一份快照交给 Registry 审计做存在性校验。
        let result = Self.merge(
            appResults: appResults,
            windowLayerSnapshot: WindowLayerFilter.currentSnapshot()
        )
        for failure in result.failedApplications {
            Self.logger.warning(
                """
                AX window enumeration failed pid=\(failure.pid, privacy: .public) \
                app=\(failure.appName, privacy: .public) error=\(failure.axErrorRawValue, privacy: .public)
                """
            )
        }
        return result
    }

    // MARK: - Cross-task-boundary value types

    /// 单个 App 子任务的产出——该 App 的全部 AX 工作已经在子任务内部做完，这里只
    /// 是把结果值带回调用方。见类型头注释里的 Sendable 说明。
    struct ApplicationFailure: Equatable, Sendable {
        let pid: ProcessID
        let appName: String
        let axErrorRawValue: Int32
    }

    struct EnumerationResult: @unchecked Sendable {
        let appResults: [AppEnumerationResult]
        let windowLayerSnapshot: WindowLayerSnapshot?
        let failedApplications: [ApplicationFailure]
    }

    struct SuppressedWindow: @unchecked Sendable {
        let id: WindowID
        let pid: ProcessID
        let ownerID: WindowID
        let element: AXUIElement
    }

    struct AppEnumerationResult: @unchecked Sendable {
        let pid: ProcessID
        private(set) var windows: [WindowInfo]
        private(set) var handles: [WindowID: AXUIElement]
        let suppressedWindows: [SuppressedWindow]
        let suppressionIsComplete: Bool
        let failure: ApplicationFailure?

        var hasUnresolvedWindows = false
        var tabbedWindowIDs: Set<WindowID> = []
        var unlistedMainWindow: (info: WindowInfo, element: AXUIElement)?

        var semanticIsComplete: Bool { failure == nil && !hasUnresolvedWindows }

        mutating func includeOtherSpaceMainWindow(
            layerSnapshot: WindowLayerSnapshot?,
            membership: (WindowID) -> SpaceClassifier.Membership?
        ) {
            guard let main = unlistedMainWindow, windows.isEmpty, main.info.pid == pid,
                  let layerSnapshot, layerSnapshot.switchableWindows[main.info.id] == pid,
                  !layerSnapshot.onScreenWindowIDs.contains(main.info.id),
                  membership(main.info.id)?.current == false else { return }
            var window = main.info
            window.isOnCurrentSpace = false
            windows = [window]
            handles[window.id] = main.element
        }
    }

    static func merge(
        appResults: [AppEnumerationResult],
        windowLayerSnapshot: WindowLayerSnapshot?
    ) -> EnumerationResult {
        let filteredResults = appResults.map { result in
            let windows = result.windows.filter { window in
                guard let snapshot = windowLayerSnapshot else { return true }
                return snapshot.permitsSemanticWindow(id: window.id, pid: result.pid)
            }
            let ids = Set(windows.map(\.id))
            return AppEnumerationResult(
                pid: result.pid,
                windows: windows,
                handles: result.handles.filter { ids.contains($0.key) },
                suppressedWindows: result.suppressedWindows,
                suppressionIsComplete: result.suppressionIsComplete,
                failure: result.failure,
                hasUnresolvedWindows: result.hasUnresolvedWindows,
                tabbedWindowIDs: result.tabbedWindowIDs.intersection(ids),
                unlistedMainWindow: result.unlistedMainWindow
            )
        }
        return EnumerationResult(
            appResults: filteredResults,
            windowLayerSnapshot: windowLayerSnapshot,
            failedApplications: filteredResults.compactMap(\.failure)
        )
    }

    /// `NSRunningApplication` 的纯值快照——真正跨子任务边界传入的输入，全是
    /// Sendable 原始类型，不携带 AppKit 对象本身。
    struct AppSnapshot: Sendable {
        let pid: ProcessID
        let appName: String
        let appBundleID: String?
        let isHiddenApp: Bool
    }

    private static func snapshotRunningApplications(windowOwners: Set<ProcessID>) -> [AppSnapshot] {
        // 常规 App + 可能临时拥有 Application Windows 的 accessory App。判据的完整理由见
        // `NSRunningApplication.canOwnApplicationWindows`——这条判据同时被 AX 观察者和前台 MRU 使用，
        // 三条入口必须同口径。
        return WindowApplicationIdentity.applications(windowOwners: windowOwners)
            .map {
                AppSnapshot(
                    pid: $0.pid,
                    appName: $0.app.localizedName ?? "",
                    appBundleID: $0.app.bundleIdentifier,
                    isHiddenApp: $0.app.isHidden
                )
            }
    }

    // MARK: - Per-app enumeration (runs inside one task)

    /// 单个 App 的枚举——这里发生的每一次 `AXUIElementCopyAttributeValue` 都是同步
    /// mach IPC，是唯一真正的「卡死点」，所以靠 `AXUIElementSetMessagingTimeout`
    /// 兜底；这层本身不额外套超时/重试，交给 messaging timeout 的语义处理。
    private func enumerateWindows(of app: AppSnapshot, probeMainWindow: Bool) -> AppEnumerationResult {
        let axApp = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)

        var windowsRef: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        guard error == .success, let axWindows = Self.validatedElements(windowsRef) else {
            return AppEnumerationResult(
                pid: app.pid,
                windows: [],
                handles: [:],
                suppressedWindows: [],
                suppressionIsComplete: false,
                failure: ApplicationFailure(
                    pid: app.pid,
                    appName: app.appName,
                    axErrorRawValue: (error == .success ? AXError.illegalArgument : error).rawValue
                )
            )
        }

        var result = enumerateWindows(axWindows.map(inspect), of: app)
        // 冷启动时，另一桌面的 App 可能返回空 AXWindows，却仍提供真实的 AXMainWindow。
        // 在后台读取候选。只有 WindowStore 核实窗口归属和桌面后才能纳入切换列表。
        if probeMainWindow, axWindows.isEmpty,
           let main = Self.elementAttribute(axApp, kAXMainWindowAttribute) {
            let candidate = inspect(main)
            var owner: pid_t = 0
            if candidate.subrole == kAXStandardWindowSubrole,
               AXUIElementGetPid(main, &owner) == .success, owner == app.pid,
               let info = windowInfo(for: candidate, pid: app.pid, appName: app.appName,
                                     appBundleID: app.appBundleID, isHiddenApp: app.isHiddenApp,
                                     windowLayerSnapshot: nil) {
                result.unlistedMainWindow = (info, main)
            }
        }
        return result
    }

    /// 同一个 AX 元素的身份只读取一次，供 owner 匹配、过滤、登记共用。
    struct Element {
        let handle: AXUIElement
        let role: String?
        let subrole: String?
        let id: WindowID?

        var isUnresolved: Bool {
            guard let role else { return true }
            if role == kAXSheetRole { return id == nil }
            guard role == kAXWindowRole else { return false }
            guard let subrole else { return true }
            return (subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole) && id == nil
        }
    }

    /// 只有缺失的标准窗口才会让 owner 产生歧义，缺少 ID 的 sheet 不会。
    static func standardWindowIDs(in elements: [Element]) -> [WindowID] {
        var ids: [WindowID] = []
        for element in elements where element.role == nil || element.role == kAXWindowRole {
            guard let subrole = element.subrole else { return [] }
            guard subrole == kAXStandardWindowSubrole else { continue }
            guard element.role != nil, let id = element.id else { return [] }
            ids.append(id)
        }
        return ids
    }

    func inspect(_ handle: AXUIElement) -> Element {
        Element(handle: handle, role: Self.stringAttribute(handle, kAXRoleAttribute),
                subrole: Self.stringAttribute(handle, kAXSubroleAttribute), id: resolver.windowID(for: handle))
    }

    func enumerateWindows(_ elements: [Element], of app: AppSnapshot) -> AppEnumerationResult {
        var windows: [WindowInfo] = []
        var handles: [WindowID: AXUIElement] = [:]
        var suppressedWindows: [SuppressedWindow] = []
        var tabbedWindowIDs = Set<WindowID>()
        var unresolved = elements.contains(where: \.isUnresolved)
        var suppressionIsComplete = !unresolved
        let standardWindowIDs = Self.standardWindowIDs(in: elements)

        for element in elements {
            guard let id = element.id else { continue }
            if let suppressed = suppressedWindow(for: element, pid: app.pid, ownerCandidateIDs: standardWindowIDs) {
                suppressedWindows.append(suppressed)
                continue
            }
            if element.role == kAXSheetRole {
                unresolved = true
                suppressionIsComplete = false
                continue
            }
            guard element.role == kAXWindowRole else { continue }
            if let sheets = attachedSheets(of: element.handle, ownerID: id, pid: app.pid, tabbedWindowIDs: &tabbedWindowIDs) {
                suppressedWindows.append(contentsOf: sheets)
            } else {
                suppressionIsComplete = false
            }
            guard let window = windowInfo(
                for: element,
                pid: app.pid,
                appName: app.appName,
                appBundleID: app.appBundleID,
                isHiddenApp: app.isHiddenApp,
                windowLayerSnapshot: nil
            ) else { continue }
            windows.append(window)
            handles[id] = element.handle
        }
        return AppEnumerationResult(
            pid: app.pid, windows: windows, handles: handles, suppressedWindows: suppressedWindows,
            suppressionIsComplete: suppressionIsComplete, failure: nil, hasUnresolvedWindows: unresolved,
            tabbedWindowIDs: tabbedWindowIDs
        )
    }

    /// Sheet 与能唯一定位 owner 的模态框随父窗口切换。
    func suppressedWindow(
        for element: Element,
        pid: ProcessID,
        ownerCandidateIDs: [WindowID]
    ) -> SuppressedWindow? {
        guard let id = element.id else { return nil }
        if element.role == kAXSheetRole {
            guard let owner = Self.elementAttribute(element.handle, kAXWindowAttribute),
                  let ownerID = resolver.windowID(for: owner), id != ownerID else { return nil }
            return SuppressedWindow(id: id, pid: pid, ownerID: ownerID, element: element.handle)
        }
        guard element.role == kAXWindowRole, element.subrole == kAXDialogSubrole,
              let ownerID = Self.modalDialogOwnerID(
                  subrole: element.subrole,
                  isModal: Self.boolAttribute(element.handle, kAXModalAttribute) ?? false,
                  ownerCandidateIDs: ownerCandidateIDs
              )
        else { return nil }
        return SuppressedWindow(id: id, pid: pid, ownerID: ownerID, element: element.handle)
    }

    static func modalDialogOwnerID(
        subrole: String?,
        isModal: Bool,
        ownerCandidateIDs: [WindowID]
    ) -> WindowID? {
        guard subrole == kAXDialogSubrole, isModal else { return nil }
        let candidates = Set(ownerCandidateIDs)
        guard candidates.count == 1 else { return nil }
        return candidates.first
    }

    private func attachedSheets(
        of window: AXUIElement, ownerID: WindowID, pid: ProcessID, tabbedWindowIDs: inout Set<WindowID>
    ) -> [SuppressedWindow]? {
        guard let children = Self.elementsAttribute(window, kAXChildrenAttribute) else { return nil }
        var sheets: [SuppressedWindow] = []
        for child in children {
            guard let role = Self.stringAttribute(child, kAXRoleAttribute) else { return nil }
            // 复用现有子元素遍历。AXTabButton 的窗口 ID 属于所选窗口，不能据此猜测其它标签的身份。
            if role == kAXTabGroupRole, let tabs = Self.elementsAttribute(child, kAXTabsAttribute), tabs.count > 1 {
                tabbedWindowIDs.insert(ownerID)
            }
            guard role == kAXSheetRole else { continue }
            guard let id = resolver.windowID(for: child), id != ownerID else { return nil }
            sheets.append(SuppressedWindow(id: id, pid: pid, ownerID: ownerID, element: child))
        }
        return sheets
    }

    /// 枚举、新建通知和精确恢复共用同一套语义过滤。
    func windowInfo(
        for candidate: Element,
        pid: ProcessID,
        appName: String,
        appBundleID: String?,
        isHiddenApp: Bool,
        windowLayerSnapshot: WindowLayerSnapshot? = WindowLayerFilter.currentSnapshot()
    ) -> WindowInfo? {
        guard candidate.role == kAXWindowRole, let windowID = candidate.id,
              let subrole = candidate.subrole,
              subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return nil }
        let element = candidate.handle
        let axTitle = Self.stringAttribute(element, kAXTitleAttribute)
        let axMinimized = Self.boolAttribute(element, kAXMinimizedAttribute)
        // Some apps expose an empty decorative surface as a layer-0 AXDialog.
        // Only discard it when every AX read confirms that it has no content or active role.
        if subrole == kAXDialogSubrole, axTitle == "",
           Self.isEmptyAuxiliaryDialog(
               title: axTitle,
               childCount: Self.elementsAttribute(element, kAXChildrenAttribute)?.count,
               isMinimized: axMinimized,
               isModal: Self.boolAttribute(element, kAXModalAttribute),
               isMain: Self.boolAttribute(element, kAXMainAttribute),
               isFocused: Self.boolAttribute(element, kAXFocusedAttribute)
           ) {
            return nil
        }
        let title = axTitle ?? ""
        let isMinimized = axMinimized ?? false

        // 尺寸过滤：零尺寸 且 无标题 且 非最小化——大概率是不可见的辅助/装饰窗口。
        if Self.isZeroSize(element), title.isEmpty, !isMinimized {
            return nil
        }

        // fail-open：只有窗口服务器明确把同一 ID+PID 标成非标准 layer 时才排除。快照漏项或
        // 身份冲突都由更强的 AX 语义证据胜出，避免一次弱来源残缺把真实窗口误删。
        if let windowLayerSnapshot,
           !windowLayerSnapshot.permitsSemanticWindow(id: windowID, pid: pid) {
            Self.logger.info(
                "dropping non-standard-layer window id=\(windowID, privacy: .public) pid=\(pid, privacy: .public)"
            )
            return nil
        }

        let pinyinAppName: String? = pinyinEnabled ? PinyinTransformer.pinyin(for: appName) : nil
        let pinyinTitle: String? = pinyinEnabled ? PinyinTransformer.pinyin(for: title) : nil

        return WindowInfo(
            id: windowID,
            pid: pid,
            appName: appName,
            appBundleID: appBundleID,
            title: title,
            isMinimized: isMinimized,
            isHiddenApp: isHiddenApp,
            isOnCurrentSpace: true, // Spike 2 确认：AX 只能枚举到当前 Space 的窗口
            pinyinAppName: pinyinAppName,
            pinyinTitle: pinyinTitle
        )
    }

    static func isEmptyAuxiliaryDialog(
        title: String?,
        childCount: Int?,
        isMinimized: Bool?,
        isModal: Bool?,
        isMain: Bool?,
        isFocused: Bool?
    ) -> Bool {
        title == "" && childCount == 0
            && isMinimized == false && isModal == false
            && isMain == false && isFocused == false
    }

    // MARK: - AX attribute helpers

    static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value as? String
    }

    private static func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value as? Bool
    }

    /// Swift 的 CF 数组桥接只检查容器，非 AX 对象也能通过 as? [AXUIElement]。
    static func validatedElements(_ value: CFTypeRef?) -> [AXUIElement]? {
        guard let elements = value as? [AnyObject],
              elements.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return elements as? [AXUIElement]
    }

    static func elementsAttribute(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return validatedElements(value)
    }

    private static func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement) // swiftlint:disable:this force_cast -- CFGetTypeID 已确认类型
    }

    private static func isZeroSize(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value)
        guard error == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else {
            return false // 读不到尺寸就不当零尺寸处理，避免误杀正常窗口
        }

        let axValue = value as! AXValue // swiftlint:disable:this force_cast -- CFGetTypeID 已确认类型
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return false }
        return size.width == 0 && size.height == 0
    }
}
