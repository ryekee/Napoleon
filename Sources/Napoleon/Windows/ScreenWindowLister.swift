import CoreGraphics
import NapoleonCore
import ScreenCaptureKit

/// 一个真实 App 窗口，来自 `SCShareableContent`——覆盖**所有 Space（含全屏）**，
/// 不像 `WindowEnumerator`（AX 枚举）只能看到当前 Space。
struct ScreenWindow: Equatable, Sendable {
    let windowID: WindowID
    let pid: ProcessID
    let appName: String
    let appBundleID: String?
    let frame: CGRect
    let isOnScreen: Bool // SCWindow.isOnScreen：当前屏可见（≈当前 Space）
}

/// 过滤 WindowStore 和缩略图服务共享的快照，无需再次获取屏幕内容。
final class ScreenWindowLister {
    /// 系统 chrome 拒绝名单：这些 bundleID 背后的窗口都是非 App 的系统 UI 组件
    /// （菜单栏项、Dock、Shield 等），即便偶尔满足其它规则也一律排除。
    private static let denylistedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.WindowManager",
        "com.apple.wallpaper",
        "com.apple.systemuiserver",
        "com.apple.WindowServer"
    ]

    func windows(from content: SCShareableContent) -> [ScreenWindow] {
        content.windows.compactMap { window -> ScreenWindow? in
            let bundleID = window.owningApplication?.bundleIdentifier
            let appName = window.owningApplication?.applicationName ?? ""
            let title = window.title ?? ""

            guard Self.isRealAppWindow(
                windowLayer: window.windowLayer,
                bundleID: bundleID,
                appName: appName,
                title: title,
                frame: window.frame
            ) else {
                return nil
            }

            guard let processID = window.owningApplication?.processID else {
                return nil
            }

            return ScreenWindow(
                windowID: WindowID(window.windowID),
                pid: ProcessID(processID),
                appName: appName,
                appBundleID: bundleID,
                frame: window.frame,
                isOnScreen: window.isOnScreen
            )
        }
    }

    /// 纯过滤谓词（可单测）：判断一个 SC 窗口是否是「真实 App 窗口」。全部满足才 true：
    /// 1. `windowLayer == 0`（正常窗口层；菜单栏项/Dock/Shield 等都在非 0 层）。
    /// 2. `!title.isEmpty`（真实 App 窗口基本都有标题；系统 chrome 多为空或占位）。
    /// 3. `!appName.isEmpty`。
    /// 4. `frame` 至少 50x50（滤掉 1x1 Shield、菜单栏小项）。
    /// 5. `bundleID` 不在系统 chrome 拒绝名单里，且不为 nil——spike 里 `owningApplication`
    ///    为空的那些 underbelly/Menubar/Shield/Backstop 都没有正常 bundleID，一律排除。
    static func isRealAppWindow(windowLayer: Int, bundleID: String?, appName: String, title: String, frame: CGRect) -> Bool {
        guard windowLayer == 0 else { return false }
        guard !title.isEmpty else { return false }
        guard !appName.isEmpty else { return false }
        guard frame.width >= 50, frame.height >= 50 else { return false }
        guard let bundleID, !denylistedBundleIDs.contains(bundleID) else { return false }
        return true
    }
}
