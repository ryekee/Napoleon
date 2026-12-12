import AppKit
import NapoleonCore
import Testing
@testable import Napoleon

@Suite struct SwitcherItemTests {
    private func window(
        id: WindowID,
        pid: ProcessID,
        bundleID: String?,
        title: String = ""
    ) -> WindowInfo {
        WindowInfo(id: id, pid: pid, appName: "App", appBundleID: bundleID, title: title)
    }

    @Test func windowModeKeepsEveryWindowInMRUOrder() {
        let windows = [
            window(id: 1, pid: 10, bundleID: "a"),
            window(id: 2, pid: 10, bundleID: "a")
        ]
        #expect(SwitcherItem.make(from: windows, groupByApplication: false).map(\.id) == [1, 2])
    }

    @Test func applicationModeGroupsByBundleAndKeepsFirstWindowAsRepresentative() {
        let windows = [
            window(id: 1, pid: 10, bundleID: "a", title: "Newest A"),
            window(id: 2, pid: 20, bundleID: "b"),
            window(id: 3, pid: 11, bundleID: "a", title: "Older A")
        ]
        let items = SwitcherItem.make(from: windows, groupByApplication: true)
        #expect(items.map(\.id) == [1, 2])
        #expect(items[0].windows.map(\.id) == [1, 3])
    }

    @Test func missingBundleIDFallsBackToPid() {
        let windows = [
            window(id: 1, pid: 10, bundleID: nil),
            window(id: 2, pid: 10, bundleID: nil),
            window(id: 3, pid: 20, bundleID: nil)
        ]
        #expect(SwitcherItem.make(from: windows, groupByApplication: true).map(\.windows.count) == [2, 1])
    }

    @Test func closeOnAWindowRequiresBothWindowIDAndOwner() {
        let clicked = window(id: 1, pid: 10, bundleID: "a")
        let target = WindowCloseTarget(clicked)
        #expect(target == WindowCloseTarget(clicked))
        #expect(target != WindowCloseTarget(window(id: 2, pid: 10, bundleID: "a")))
        #expect(target != WindowCloseTarget(window(id: 1, pid: 11, bundleID: "a")))
    }

    @Test func searchedGroupClosesOnlyThePreviewUnlessTheBatchMenuIsChosen() {
        var minimized = window(id: 3, pid: 11, bundleID: "a")
        minimized.isMinimized = true
        let all = [
            window(id: 1, pid: 10, bundleID: "a", title: "Match"),
            window(id: 2, pid: 20, bundleID: "b", title: "Match"),
            minimized
        ]
        let visible = WindowFilter.apply(all, mode: .allWindows, scope: .init())
        let results = WindowFilter.search(visible, query: "Match")
        let first = SwitcherItem.make(from: results, groupByApplication: true)[0]
        let single = WindowCloseTarget(first.primary)
        #expect(all.filter { WindowCloseTarget($0) == single }.map(\.id) == [1])
        let batch = WindowCloseTarget.snapshot(for: SwitcherApplicationKey(first.primary), in: all)
        #expect(batch == [single, WindowCloseTarget(minimized)])
        #expect(!batch.contains(WindowCloseTarget(window(id: 4, pid: 10, bundleID: "a"))))
        #expect(!batch.contains(WindowCloseTarget(window(id: 3, pid: 12, bundleID: "a"))))
    }

    @MainActor @Test func groupedCardButtonClosesItsCycledFrontPreviewAndRightClickOffersTheGroup() throws {
        let first = window(id: 1, pid: 10, bundleID: "a", title: "One")
        let front = window(id: 2, pid: 10, bundleID: "a", title: "Two")
        let view = SwitcherView(frame: .zero)
        let panel = OverlayPanel()
        panel.contentView = view
        let layout = view.render(items: [SwitcherItem([first, front], primaryIndex: 1)], selected: 0,
                                 query: "", groupingByApplication: true, showsGroupingToggle: true,
                                 iconProvider: { _ in nil }, thumbnailProvider: { _ in nil })
        panel.setContentSize(layout.contentSize)
        view.layoutSubtreeIfNeeded()
        let point = view.convert(NSPoint(x: layout.contentSize.width / 2, y: layout.contentSize.height / 2), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                            clickCount: 1, pressure: 0))
        }

        var closed: WindowCloseTarget?
        var group: SwitcherApplicationKey?
        view.onClose = { closed = $0 }
        view.onGroupMenu = { key, _, _ in group = key }
        view.mouseMoved(with: try event(.mouseMoved))
        func closeButton(in parent: NSView) -> NSButton? {
            if let button = parent as? NSButton, button.toolTip?.contains(front.title) == true { return button }
            return parent.subviews.lazy.compactMap { closeButton(in: $0) }.first
        }
        let close = try #require(closeButton(in: view))
        close.performClick(nil)
        #expect(closed == WindowCloseTarget(front))
        #expect(group == nil)
        closed = nil
        view.rightMouseDown(with: try event(.rightMouseDown))
        #expect(closed == nil)
        #expect(group == SwitcherApplicationKey(front))
    }

    @Test func closingAnUnbundledGroupMatchesOnlyItsPID() {
        let windows = [
            window(id: 1, pid: 10, bundleID: nil),
            window(id: 2, pid: 10, bundleID: ""),
            window(id: 3, pid: 20, bundleID: nil)
        ]
        let targets = WindowCloseTarget.snapshot(for: SwitcherApplicationKey(windows[0]), in: windows)
        #expect(targets == Set(windows.prefix(2).map(WindowCloseTarget.init)))
    }

    @MainActor @Test func stackedThumbnailsUseOnlyTwoOtherWindowsInMRUOrder() {
        let windows = (1...4).map { window(id: WindowID($0), pid: 10, bundleID: "a") }
        let view = SwitcherView(frame: .zero)
        var requests: [WindowID] = []
        _ = view.render(items: [SwitcherItem(windows, primaryIndex: 1)], selected: 0,
                        query: "", groupingByApplication: true, showsGroupingToggle: true,
                        iconProvider: { _ in nil }, thumbnailProvider: { requests.append($0); return nil })
        #expect(requests == [1, 3, 2])
    }

    @Test func cyclingPrimaryKeepsStableCardIdentityAndWraps() {
        let item = SwitcherItem([
            window(id: 1, pid: 10, bundleID: "a", title: "One"),
            window(id: 2, pid: 10, bundleID: "a", title: "Two"),
            window(id: 3, pid: 10, bundleID: "a", title: "Three")
        ])

        let second = item.steppingPrimary(backward: false)
        #expect(second.id == 1)
        #expect(second.primary.id == 2)
        #expect(second.steppingPrimary(backward: true).primary.id == 1)
        #expect(item.steppingPrimary(backward: true).primary.id == 3)
    }
}
