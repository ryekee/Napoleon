import CoreGraphics
import NapoleonCore

/// Task X4：私有 CGS API 封装——判定一个跨 Space windowID 是否位于全屏 Space（type==4）。
/// Spike（`spikes/window-space-class/main.swift`，macOS 26 已实测）验证过这套 dlsym 绑定/
/// 参数：`CGSCopySpacesForWindows(cid, 0x7, [windowID]) -> [Int]`（该窗口所在的 space id 列表）
/// + `CGSCopyManagedDisplaySpaces(cid)`（各 display 的 Space 列表，`type==4` 即全屏）。这里
/// 原样复用同一套签名/dlsym 探测方式，不做改动。
///
/// 私有 API 一律 dlsym 探测、缓存进 `static let`（探测只做一次，dlsym 不便宜）；任一符号缺失
/// （系统版本变化导致私有符号消失）时窗口分类返回 nil，由调用方保留上一份可靠元数据，
/// 不会崩溃，也不会用失败结果覆盖已知事实。
///
/// 不是 `Sendable`——只作为 `WindowStore`（`@MainActor`）的私有存储属性使用，跟同类型的
/// `ScreenWindowLister`/`WindowEnumerator` 一样不需要跨 actor 传递。
final class SpaceClassifier {
    private typealias CGSConnectionID = Int32
    private typealias MainConnFn = @convention(c) () -> CGSConnectionID
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (CGSConnectionID) -> Unmanaged<CFArray>?
    // CGSCopySpacesForWindows(cid, mask, windowIDsArray) -> spaceIDs；mask 0x7 = current|other|all
    // （与 spike 一致，查一个 windowID 所在的所有 space，不限于当前可见的那个）。
    private typealias CopySpacesForWindowsFn = @convention(c) (CGSConnectionID, UInt32, CFArray) -> Unmanaged<CFArray>?

    private static func sym<T>(_ name: String, _ type: T.Type) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) /* RTLD_DEFAULT */ else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    private static let mainConnectionFn: MainConnFn? = sym("CGSMainConnectionID", MainConnFn.self)
    private static let copyManagedDisplaySpacesFn: CopyManagedDisplaySpacesFn? =
        sym("CGSCopyManagedDisplaySpaces", CopyManagedDisplaySpacesFn.self)
            ?? sym("SLSCopyManagedDisplaySpaces", CopyManagedDisplaySpacesFn.self)
    private static let copySpacesForWindowsFn: CopySpacesForWindowsFn? =
        sym("CGSCopySpacesForWindows", CopySpacesForWindowsFn.self)
            ?? sym("SLSCopySpacesForWindows", CopySpacesForWindowsFn.self)

    private static let spacesForWindowsMask: UInt32 = 0x7

    private var fullscreenSpaceIDs: Set<Int> = []
    private(set) var allSpaceIDs: Set<Int> = []

    /// 全屏逃生：用户此刻所在的 Space（任一 display 的 `Current Space`）是不是全屏（`type==4`）。
    /// `refresh()` 每次审计时重算；私有符号缺失/CGS 查询失败时保留上一次成功值，避免一次瞬态
    /// 失败把全屏状态误降成普通桌面。多 display 时只要有一个 display 的当前 Space 是全屏就为
    /// `true`——单 display（最常见）下即精确等于「当前 Space 是否全屏」；多 display 下偏保守地
    /// 多显示窗口（只会让列表更全、绝不漏显该显的窗口），是可接受的 v1 取舍。
    private(set) var currentSpaceIsFullscreen: Bool = false

    /// 各显示器正在显示的桌面和全屏 Space。全部是普通桌面时才记录为逃生锚点。
    private(set) var currentSpaceIDs: Set<Int> = []

    init() {}

    /// 重新扫一遍当前 Space 拓扑，重建 `fullscreenSpaceIDs`。每次审计
    /// （`WindowStore.auditNow` 应用弱来源元数据之前）调一次，保证跟本次要分类的窗口快照
    /// 处在同一个 Space 拓扑状态下——CGS 调用是本地 IPC（同机 Window Server 往返，无网络），
    /// 可以放心按审计节奏调用，不需要额外节流/缓存有效期。失败返回 false 且不覆盖上一份好快照。
    @discardableResult
    func refresh() -> Bool {
        guard
            let mainConnectionFn = Self.mainConnectionFn,
            let copyManagedDisplaySpacesFn = Self.copyManagedDisplaySpacesFn
        else {
            return false
        }

        let cid = mainConnectionFn()
        guard let displays = copyManagedDisplaySpacesFn(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }

        return refresh(from: displays)
    }

    /// 过渡状态或缺少一块显示器的数据时，不能据此排除另一块屏上的窗口。
    @discardableResult
    func refresh(from displays: [[String: Any]]) -> Bool {
        var fullscreenIDs = Set<Int>()
        var allIDs = Set<Int>()
        var currentIDs = Set<Int>()
        func identifier(_ space: [String: Any]) -> Int? {
            (space["id64"] as? Int) ?? (space["ManagedSpaceID"] as? Int)
        }
        guard !displays.isEmpty else { return false }
        for display in displays {
            guard let spaces = display["Spaces"] as? [[String: Any]],
                  let current = display["Current Space"] as? [String: Any],
                  let currentID = identifier(current),
                  let type = current["type"] as? Int, type == 0 || type == 4,
                  spaces.contains(where: { identifier($0) == currentID && $0["type"] as? Int == type })
            else { return false }
            currentIDs.insert(currentID)
            for space in spaces {
                guard let id = identifier(space), let type = space["type"] as? Int else { return false }
                allIDs.insert(id)
                if type == 4 { fullscreenIDs.insert(id) }
            }
        }
        fullscreenSpaceIDs = fullscreenIDs
        allSpaceIDs = allIDs
        currentSpaceIsFullscreen = !currentIDs.isDisjoint(with: fullscreenIDs)
        currentSpaceIDs = currentIDs
        return true
    }

    /// 查 `windowID` 所在的全部 Space id（`CGSCopySpacesForWindows`）。私有符号缺失/查询失败
    /// 返回 `nil`，调用方不得据此产生负面结论。
    func spaceIDs(for windowID: WindowID) -> [Int]? {
        guard
            let mainConnectionFn = Self.mainConnectionFn,
            let copySpacesForWindowsFn = Self.copySpacesForWindowsFn
        else {
            return nil
        }
        let cid = mainConnectionFn()
        let windowIDs = [CGWindowID(windowID)] as CFArray
        return copySpacesForWindowsFn(cid, Self.spacesForWindowsMask, windowIDs)?.takeRetainedValue() as? [Int]
    }

    typealias Membership = (current: Bool, fullscreen: Bool, onPreviousDesktop: Bool)

    /// 同轮的漏项恢复和桌面投影共用一次 IPC。也记住空集合和失败，下一轮重新读取。
    static func queryForAudit(_ read: @escaping (WindowID) -> [Int]?) -> (WindowID) -> [Int]? {
        var results: [WindowID: [Int]?] = [:]
        return { id in
            if let result = results[id] { return result }
            let result = read(id)
            results.updateValue(result, forKey: id)
            return result
        }
    }

    func membership(spaceIDs: [Int]?, previousDesktops: Set<Int>) -> Membership? {
        guard let spaceIDs, !spaceIDs.isEmpty, spaceIDs.allSatisfy(allSpaceIDs.contains) else { return nil }
        return (!currentSpaceIDs.isDisjoint(with: spaceIDs),
                !fullscreenSpaceIDs.isDisjoint(with: spaceIDs),
                !previousDesktops.isDisjoint(with: spaceIDs))
    }
}
