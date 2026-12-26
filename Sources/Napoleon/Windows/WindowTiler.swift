import AppKit
import ApplicationServices

enum TileSide: Sendable {
    case left, right

    /// 两侧各占卡片宽度的 1/4，中间区域保留原来的切换操作。
    static func hit(x: CGFloat, in frame: CGRect) -> Self? {
        guard x >= frame.minX, x < frame.maxX else { return nil }
        let edge = frame.width / 4
        if x < frame.minX + edge { return .left }
        if x >= frame.maxX - edge { return .right }
        return nil
    }
}

/// 屏幕和工作区统一转换到 AX 坐标。原点在主屏左上角，副屏可以有负坐标。
struct TilingScreen: Sendable {
    let frame: CGRect
    let workArea: CGRect
    let scale: CGFloat

    init(frame: CGRect, visibleFrame: CGRect, scale: CGFloat, primaryTop: CGFloat) {
        func convert(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
        }
        self.frame = convert(frame)
        workArea = convert(visibleFrame)
        self.scale = scale
    }

    @MainActor static var current: [Self] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.map { Self(frame: $0.frame, visibleFrame: $0.visibleFrame,
                                  scale: $0.backingScaleFactor, primaryTop: primary.frame.maxY) }
    }

    static func destination(for window: CGRect, on screens: [Self], side: TileSide,
                            marginPixels: Int, wholePoints: Bool = false) -> CGRect? {
        // 跨屏窗口选择覆盖面积最大的屏幕。屏幕已被拔出时不猜测新位置。
        func overlap(_ screen: Self) -> CGFloat {
            let rect = screen.frame.intersection(window)
            return rect.width * rect.height
        }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }),
              overlap(screen) > 0, screen.scale > 0 else { return nil }
        let area = screen.workArea
        let pixelsInPoints = CGFloat(marginPixels) / screen.scale
        let margin = wholePoints ? pixelsInPoints.rounded(.up) : pixelsInPoints
        let outer = area.insetBy(dx: margin, dy: margin)
        guard !outer.isEmpty else { return nil }
        // 共用一条像素对齐的中线，间距只留在三个外侧边缘。
        let scale = wholePoints ? 1 : screen.scale
        let seam = (area.midX * scale).rounded() / scale
        let left = side == .left ? outer.minX : seam
        let right = side == .left ? seam : outer.maxX
        return CGRect(x: left, y: outer.minY, width: right - left, height: outer.height)
    }
}

/// 只对已确认身份的 AX 窗口操作。读取和写入均在切换器退出后的后台任务中完成。
struct WindowTiler {
    let element: AXUIElement

    func apply(side: TileSide, marginPixels: Int, screens: [TilingScreen]) -> Bool {
        guard !flag("AXFullScreen"), !flag(kAXMinimizedAttribute),
              writable(kAXPositionAttribute), writable(kAXSizeAttribute),
              let original = frame(),
              let target = TilingScreen.destination(for: original, on: screens, side: side,
                                                   marginPixels: marginPixels) else { return false }

        if original == target { return true }
        guard resize(target.size) else { return false }
        if move(target.origin), let actual = frame() {
            if actual == target { return true }
            // 部分应用会把 0.5 pt 的边距截成 0。仅在实测有偏差时向上取整，
            // 让两侧仍共用中线。移动后补一次缩放也能处理受原位置限制的窗口。
            if let aligned = TilingScreen.destination(for: original, on: screens, side: side,
                                                       marginPixels: marginPixels, wholePoints: true),
               (actual.origin == aligned.origin || move(aligned.origin)),
               resize(aligned.size), frame() == aligned { return true }
        }
        // 固定比例或最小宽度可能导致应用接受写入却放不下半屏，尽量还原原有布局。
        _ = resize(original.size)
        _ = move(original.origin)
        return false
    }

    private func flag(_ name: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success && value as? Bool == true
    }

    private func writable(_ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    private func frame() -> CGRect? {
        func read(_ name: String, type: AXValueType, into result: UnsafeMutableRawPointer) -> Bool {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
            return AXValueGetValue(value as! AXValue, type, result)
        }
        var rect = CGRect.zero
        guard read(kAXPositionAttribute, type: .cgPoint, into: &rect.origin),
              read(kAXSizeAttribute, type: .cgSize, into: &rect.size), !rect.isEmpty else { return nil }
        return rect
    }

    private func resize(_ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    private func move(_ origin: CGPoint) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }
}
