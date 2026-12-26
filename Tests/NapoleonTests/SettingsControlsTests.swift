import AppKit
import SwiftUI
import Testing
@testable import Napoleon

@MainActor
@Suite struct SettingsControlsTests {
    @Test func allSettingsIconsLoadFromTheApplication() {
        for icon in SettingsIcon.allCases {
            #expect(NSImage(named: "settings-\(icon.rawValue)") != nil)
        }
    }

    @Test func recorderRemainsAccessibleAndResumesShortcutsOnRemoval() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 50),
                              styleMask: .titled, backing: .buffered, defer: false)
        var states: [Bool] = []
        let host = NSHostingView(rootView: HotkeyRecorderView(
            chord: .constant(SettingsStore.defaultAllWindowsChord),
            conflictingChord: SettingsStore.defaultCurrentAppChord,
            onRecordingChanged: { states.append($0) }
        ))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let recorder = try #require(findRecorder(in: host))
        #expect(recorder.focusRingType == .none)
        #expect(recorder.accessibilityRole() == .button)
        #expect(recorder.accessibilityValue() as? String == "⌘Tab")
        #expect(recorder.accessibilityPerformPress())
        #expect(recorder.isRecording)
        window.contentView = nil
        #expect(!recorder.isRecording)
        #expect(states == [true, false])
    }

    private func findRecorder(in view: NSView) -> HotkeyRecorderNSView? {
        if let recorder = view as? HotkeyRecorderNSView { return recorder }
        for child in view.subviews {
            if let recorder = findRecorder(in: child) { return recorder }
        }
        return nil
    }
}
