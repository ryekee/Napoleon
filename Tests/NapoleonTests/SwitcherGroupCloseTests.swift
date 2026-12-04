import AppKit
import NapoleonCore
import Testing
@testable import Napoleon

@MainActor
@Suite(.serialized) struct SwitcherGroupCloseTests {
    @Test(arguments: [true, false])
    func contextMenuKeepsTheSamePanel(_ closeGroup: Bool) async throws {
        let suiteName = "Napoleon.SwitcherGroupCloseTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.groupWindowsByApplication = true

        let windows = (0..<3).map { _ in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 140, height: 100),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let fixtures = try windows.enumerated().map { index, window in
            WindowInfo(id: try #require(WindowID(exactly: window.windowNumber)), pid: pid,
                       appName: index < 2 ? "Test Group" : "Test Remaining",
                       appBundleID: index < 2 ? "napoleon.test.group" : "napoleon.test.remaining",
                       title: "Switcher Test \(index)")
        }
        let store = WindowStore(initialState: WindowState(windows: fixtures))
        let observers = zip(windows, fixtures).map { window, info in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { store.forget(windowID: info.id) }
            }
        }
        let panel = OverlayPanel()
        var menuTracking: [Bool] = []
        let controller = SwitcherController(windowStore: store, thumbnails: ThumbnailService(), settings: settings,
                                            overlay: panel, cancelHotkeySession: {},
                                            setContextMenuTracking: { menuTracking.append($0) })
        defer {
            controller.hotkeyDidCancel()
            observers.forEach(NotificationCenter.default.removeObserver)
            windows.forEach { $0.close() }
        }
        controller.hotkeyDidTrigger(.allWindows)
        controller.hotkeyDidReceiveChar("Switcher Test")
        let view = try #require(panel.contentView as? SwitcherView)
        #expect(panel.isVisible)
        let initialWidth = panel.frame.width
        let target = SwitcherApplicationKey(fixtures[0])
        let point = NSPoint(x: panel.frame.midX, y: panel.frame.midY)

        let finishTracking: @MainActor (NSMenu) -> Void = { menu in
            #expect(panel.isVisible)
            #expect(menu.items.first?.representedObject as? Set<WindowCloseTarget> ==
                    Set(fixtures.prefix(2).map(WindowCloseTarget.init)))
            if closeGroup { menu.performActionForItem(at: 0) }
            menu.cancelTrackingWithoutAnimation()
        }
        let menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                   object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu else { return }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), RunLoop.Mode.eventTracking.rawValue as CFString) {
                MainActor.assumeIsolated { finishTracking(menu) }
            }
        }
        defer { NotificationCenter.default.removeObserver(menuObserver) }
        view.onGroupMenu?(target, "Test Group", point)

        if closeGroup {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2))
            while store.snapshot().windows.count > 1 && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(store.snapshot().windows.map(\.id) == [fixtures[2].id])
            #expect(panel.frame.width < initialWidth)
        } else {
            #expect(store.snapshot().windows.count == fixtures.count)
            #expect(panel.frame.width == initialWidth)
        }
        #expect(menuTracking == [true, false])
        #expect(panel.isVisible)
        #expect(panel.contentView === view)
    }
}
