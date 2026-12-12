import AppKit

/// 不抢焦点的跨屏切换器容器。控制器负责内容和键盘输入。
///
/// **不抢焦点（核心约束）**：`.nonactivatingPanel` styleMask + 覆写 `canBecomeKey`/
/// `canBecomeMain` 恒为 `false`——两者缺一不可：前者只是「允许」面板在不激活 App 的前提下显示，
/// 真正杜绝它被系统提升为 key/main window（进而在用户松开 Cmd 时把焦点错误地交给浮层而不是
/// 目标窗口）靠的是这两个覆写。这是 Spotlight/Alfred 同款模式——key window 状态与 App 激活
/// 是两件独立的事，这里两者都不要。显示时也必须用 `orderFrontRegardless()`，**不能**用
/// `makeKeyAndOrderFront`（后者会尝试激活/成为 key window）。
///
/// **全屏 App 的 Space 上可见**：默认 window 在全屏 App 独占的 Space 上不显示；
/// `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]` +
/// `level = .popUpMenu` 让浮层能跟着当前 Space 走并浮在全屏内容之上。`.stationary` 防止浮层
/// 被 Mission Control/Space 切换动画一起搬走。
///
/// **多显示器**：显示前按 `NSEvent.mouseLocation` 落在哪个 `NSScreen.frame` 内定位到「鼠标所在
/// 屏」（找不到则退回 `.main`），在该屏 `visibleFrame` 内居中；并把 `contentView.layer.contentsScale`
/// 设成该屏的 `backingScaleFactor`，避免两块 scale 不同的屏之间缩略图/文字发糊。
///
/// **预创建复用**：调用方应只持有一个实例，反复 `present`/`dismiss`，不要每次触发都新建
/// `NSPanel`——新建/销毁 `NSWindow` 有不必要的开销，且会打断复用同一 CALayer 带来的
/// 视觉连续性（Task 18 的内容视图淡入/高亮态过渡）。
@MainActor
final class OverlayPanel: NSPanel {
    /// 鼠标在面板 frame 外按下时触发。Controller 用它取消本次切换，不聚焦任何候选窗口。
    var onClickOutside: (() -> Void)?

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        level = .popUpMenu
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        worksWhenModal = true
    }

    /// 松开 Cmd 时的焦点终点必须是目标窗口，不能是这个浮层——所以浮层永远不能成为
    /// key/main window。键盘输入全部由 Task 19 的 CGEventTap 直接喂给 Controller。
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 沿用布局时选定的屏幕，避免渲染途中光标跨屏导致尺寸和位置不一致。
    func present(contentSize: CGSize, placementSize: CGSize, on screen: NSScreen, topLeft: NSPoint? = nil) {
        setContentSize(contentSize)
        let visible = screen.visibleFrame
        let preferred = topLeft ?? NSPoint(
            x: visible.midX - placementSize.width / 2, y: visible.midY + placementSize.height / 2
        )
        setFrameTopLeftPoint(NSPoint(
            x: max(visible.minX, min(preferred.x, visible.maxX - contentSize.width)),
            y: min(visible.maxY, max(preferred.y, visible.minY + contentSize.height))
        ))

        contentView?.wantsLayer = true
        contentView?.layer?.contentsScale = screen.backingScaleFactor

        startOutsideClickMonitoring()
        orderFrontRegardless()
    }

    /// 隐藏浮层。面板本身不销毁，供下次 `present` 复用。
    func dismiss() {
        stopOutsideClickMonitoring()
        orderOut(nil)
    }

    func popUpContextMenu(_ menu: NSMenu, at point: NSPoint) {
        // The native menu can extend beyond the panel. Its clicks belong to the menu.
        stopOutsideClickMonitoring()
        defer { if isVisible { startOutsideClickMonitoring() } }
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    /// 同时安装 global + local monitor：
    /// - global 覆盖点到其它 App / 桌面；
    /// - local 覆盖点到 Napoleon 自己的设置窗等区域。
    /// 两条路径都按全局坐标与 panel frame 比较，面板内的卡片和快捷切换按钮不受影响。
    private func startOutsideClickMonitoring() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelIfMouseIsOutside()
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.cancelIfMouseIsOutside()
            }
            return event
        }
    }

    private func stopOutsideClickMonitoring() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func cancelIfMouseIsOutside() {
        guard isVisible, !frame.contains(NSEvent.mouseLocation) else { return }
        onClickOutside?()
    }
}
