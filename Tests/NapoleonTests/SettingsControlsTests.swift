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

    @Test func settingsMenuOptionsFitWithoutTruncation() {
        let updates = UpdateMode.allCases.map(\.menuTitle)
        let issues = DiagnosticIssue.allCases.map(\.menuTitle)
        let languages = AppLanguage.allCases.map(\.displayName)
        for titles in [updates, issues, languages] {
            #expect(Set(titles).count == titles.count)
            for title in titles {
                let label = SettingsMenuLabel(name: title)
                    .font(SettingsKeycap.font).fontDesign(.rounded).fixedSize()
                let width = NSHostingView(rootView: label).fittingSize.width
                #expect(width <= SettingsKeycap.menuWidth, "\(title) needs \(width) pt")
            }
        }
    }

    @Test(arguments: ["en", "zh-Hans", "zh-Hant", "ja"])
    func menuBarFitsAllModifiersAndANamedKeyOnOneLine(language: String) throws {
        let domain = "NapoleonTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = SettingsStore(defaults: defaults)
        let permissions = PermissionsManager { (true, true) }
        permissions.hotkeyState = .running
        let menu = MenuBarView(
            settings: settings, permissions: permissions, updateChecker: UpdateChecker(),
            dismiss: {}, onOpenSettings: {}, onOpenGuide: {}
        ).environment(\.locale, Locale(identifier: language))
        let original = NSHostingView(rootView: menu).fittingSize
        settings.allWindowsChord = Chord(keyCode: 49, modifiers: Chord.canonicalMask)
        #expect(settings.allWindowsChord.keycapLabels == ["⌃", "⌥", "⇧", "⌘", "Space"])
        #expect(NSHostingView(rootView: menu).fittingSize == original)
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
