import AppKit
import NapoleonCore
import SwiftUI
import Testing
@testable import Napoleon

@Suite struct WindowTilingTests {
    private let retina = TilingScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                       visibleFrame: CGRect(x: 0, y: 60, width: 1440, height: 810),
                                       scale: 2, primaryTop: 900)

    @Test func marginsInPixelsLeaveNoGapAtTheSeam() throws {
        let window = CGRect(x: 80, y: 90, width: 600, height: 400)
        for pixels in [1, 8, 20] {
            let inset = CGFloat(pixels) / 2
            let left = try #require(TilingScreen.destination(for: window, on: [retina], side: .left, marginPixels: pixels))
            let right = try #require(TilingScreen.destination(for: window, on: [retina], side: .right, marginPixels: pixels))
            #expect(left == CGRect(x: inset, y: 30 + inset, width: 720 - inset, height: 810 - 2 * inset))
            #expect(right.minX == left.maxX)
            #expect(right.maxX == 1440 - inset)
            #expect(left.size == right.size)
        }
    }

    @Test func wholePointWindowsKeepTheSmallestMarginAndShareTheSeam() throws {
        for pixels in 1...20 {
            let left = try #require(TilingScreen.destination(for: retina.frame, on: [retina], side: .left,
                                                               marginPixels: pixels, wholePoints: true))
            let right = try #require(TilingScreen.destination(for: retina.frame, on: [retina], side: .right,
                                                                marginPixels: pixels, wholePoints: true))
            let inset = CGFloat((pixels + 1) / 2)
            #expect(left.minX == inset && left.minY == retina.workArea.minY + inset)
            #expect(right.maxX == retina.workArea.maxX - inset && right.maxY == retina.workArea.maxY - inset)
            #expect(left.maxX == right.minX)
        }
    }

    @Test func aStraddlingWindowUsesTheLargestIntersectionAndThatDisplaysScale() throws {
        let external = TilingScreen(frame: CGRect(x: -1920, y: 200, width: 1920, height: 1080),
                                    visibleFrame: CGRect(x: -1860, y: 200, width: 1860, height: 1056),
                                    scale: 1, primaryTop: 900)
        let screens = [retina, external]
        let window = CGRect(x: -550, y: 0, width: 740, height: 410)
        let result = TilingScreen.destination(for: window, on: screens, side: .left, marginPixels: 8)
        #expect(result == CGRect(x: -1852, y: -348, width: 922, height: 1040))
        let detached = window.offsetBy(dx: -5000, dy: 0)
        #expect(TilingScreen.destination(for: detached, on: screens, side: .right, marginPixels: 8) == nil)
    }

    @Test func zonesScaleWithEveryCardSize() {
        for size in CardSizeOption.allCases {
            let frame = CGRect(origin: CGPoint(x: 200, y: 0), size: SwitcherStyle(cardSize: size).cardSize)
            #expect(TileSide.hit(x: frame.minX + frame.width * 0.249, in: frame) == .left)
            #expect(TileSide.hit(x: frame.minX + frame.width * 0.25, in: frame) == nil)
            #expect(TileSide.hit(x: frame.midX, in: frame) == nil)
            #expect(TileSide.hit(x: frame.minX + frame.width * 0.75, in: frame) == .right)
        }
    }

    @MainActor @Test func onlyAnExplicitClickOnTheSameFrontWindowCanTile() throws {
        let first = WindowInfo(id: 10, pid: 1, appName: "Preview", appBundleID: "com.apple.Preview", title: "First")
        let next = WindowInfo(id: 11, pid: 1, appName: "Preview", appBundleID: "com.apple.Preview", title: "Next")
        let panel = OverlayPanel()
        let view = SwitcherView(frame: .zero)
        panel.contentView = view
        var clicks: [TileSide?] = []
        view.onClick = { _, side in clicks.append(side) }
        func render(front: Int) {
            let layout = view.render(items: [SwitcherItem([first, next], primaryIndex: front)], selected: 0,
                                     query: "", groupingByApplication: true, showsGroupingToggle: true,
                                     iconProvider: { _ in nil }, thumbnailProvider: { _ in nil })
            panel.setContentSize(layout.contentSize)
            view.layoutSubtreeIfNeeded()
        }
        func event(_ type: NSEvent.EventType, _ fraction: CGFloat) throws -> NSEvent {
            let x = SwitcherMetrics.containerPadding + SwitcherStyle.default.cardSize.width * fraction
            let point = view.convert(CGPoint(x: x, y: view.bounds.midY), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .command,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        func click(_ fraction: CGFloat) throws {
            view.mouseDown(with: try event(.leftMouseDown, fraction))
            view.mouseUp(with: try event(.leftMouseUp, fraction))
        }
        render(front: 0)
        try click(0.1)
        #expect(clicks == [nil])
        view.canTile = { $0.id == next.id }
        render(front: 0)
        try click(0.9)
        #expect(clicks == [nil, nil])
        render(front: 1)
        view.mouseMoved(with: try event(.mouseMoved, 0.5))
        view.mouseMoved(with: try event(.mouseMoved, 0.1))
        func cue(in parent: NSView) -> NSHostingView<EdgeTilingCue>? {
            if let hint = parent as? NSHostingView<EdgeTilingCue> { return hint }
            return parent.subviews.lazy.compactMap { cue(in: $0) }.first
        }
        let hint = try #require(cue(in: view))
        #expect(hint.rootView.side == .left && !hint.isHidden)
        view.mouseMoved(with: try event(.mouseMoved, 0.9))
        #expect(hint.rootView.side == .right)
        view.mouseMoved(with: try event(.mouseMoved, 0.5))
        #expect(hint.isHidden)
        view.mouseDown(with: try event(.leftMouseDown, 0.9))
        render(front: 0)
        view.mouseUp(with: try event(.leftMouseUp, 0.9))
        render(front: 1)
        view.mouseDown(with: try event(.leftMouseDown, 0.5))
        view.mouseUp(with: try event(.leftMouseUp, 0.1))
        #expect(clicks.count == 2)
        try click(0.1)
        try click(0.5)
        try click(0.9)
        #expect(clicks == [nil, nil, .left, nil, .right])
    }
}
