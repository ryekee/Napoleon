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

    @Test func expandedAppearanceKeepsAFullRowForTheScreenMargin() throws {
        let domain = "NapoleonTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = SettingsStore(defaults: defaults)
        settings.edgeTilingEnabled = true
        let card = SwitcherBehaviorCard(settings: settings)
            .environment(\.settingsLayout, .window)
            .environment(\.showSettingsKeys, true)
            .environment(SettingsChoices())
            .toggleStyle(SettingsSwitchStyle())
            .padding(.horizontal, SettingsLayout.sectionGap)
        let host = NSHostingView(rootView: card)
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: SettingsWindowController.preferredSize),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func frame(_ key: SettingsKey) throws -> CGRect {
            let control = try #require(window.target(for: key))
            return control.convert(control.bounds, to: nil)
        }
        let toggle = try frame(.init("e"))
        let margin = try frame(.init("←", .shift))
        let delay = try frame(.init("←"))
        #expect(toggle.midY - margin.midY >= SettingsLayout.rowHeight)
        #expect(margin.midY - delay.midY >= SettingsLayout.rowHeight)
        #expect(margin.minX == delay.minX)
        let cache = try frame(.init("k"))
        #expect(delay.midY - cache.midY >= SettingsLayout.rowHeight)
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

    @Test func settingsKeysRequireCommandAndUseTheDisplayedModifiers() throws {
        func event(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18
            ))
        }
        #expect(SettingsKey(event: try event([])) == nil)
        #expect(SettingsKey(event: try event(.command)) == .tab(0))
        #expect(SettingsKey(event: try event([.command, .option]))?.label == "⌥⌘1")
        #expect(SettingsKey("k", .shift).label == "⇧⌘K")
    }

    @Test func arrowHintsMatchFunctionKeyEvents() throws {
        for (code, character, label) in [(123, "\u{f702}", "⌘←"), (124, "\u{f703}", "⌘→")] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .function, .numericPad],
                timestamp: 0, windowNumber: 0, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)
            ))
            #expect(SettingsKey(event: event)?.label == label)
        }
    }

    private func menuKey(_ characters: String, flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeatKey, keyCode: 0
        ))
    }

    @Test func menuNavigationOnlyCommitsOnConfirmation() throws {
        let choices = SettingsChoices()
        var changes: [Int] = []
        let menu = SettingsChoices.Menu(key: .init("b"), title: "Automatic updates",
                                        labels: UpdateMode.allCases.map(\.menuTitle), selected: 1) { changes.append($0) }
        choices.present(menu)
        #expect(choices.highlighted == 1)
        #expect(choices.handle(try menuKey("\u{f701}", flags: .function)))
        #expect(choices.highlighted == 2)
        #expect(choices.handle(try menuKey("\u{1b}")))
        #expect(choices.menu == nil)
        #expect(changes.isEmpty)

        choices.present(menu)
        #expect(choices.handle(try menuKey("\u{f700}", flags: .function)))
        #expect(choices.handle(try menuKey("\r")))
        #expect(choices.menu == nil)
        #expect(changes == [0])
        choices.present(menu)
        #expect(choices.handle(try menuKey(" ")))
        #expect(changes == [0])
    }

    @Test func menuNumbersAcceptHeldCommandAndDoNotLeakIntoTabShortcuts() throws {
        let choices = SettingsChoices()
        var changes: [Int] = []
        let menu = SettingsChoices.Menu(key: .init("g"), title: "Interface language",
                                        labels: AppLanguage.allCases.map(\.displayName), selected: 0) { changes.append($0) }
        for flags: NSEvent.ModifierFlags in [[], .command] {
            choices.present(menu)
            #expect(choices.handle(try menuKey("3", flags: flags, repeatKey: true)))
            #expect(choices.handle(try menuKey("9", flags: flags)))
            #expect(choices.menu != nil)
            #expect(choices.handle(try menuKey("3", flags: flags)))
            #expect(choices.menu == nil)
            #expect(!choices.handle(try menuKey("3", flags: .command)))
        }
        #expect(changes == [2, 2])
    }

    @Test func settingsMenuUsesTheLiveBindingAndDismissesOnDeactivation() throws {
        let choices = SettingsChoices()
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 350),
                                    styleMask: .titled, backing: .buffered, defer: false)
        window.choices = choices
        var value = 32
        let host = NSHostingView(rootView: SettingsMenu(
            title: "Thumbnail cache", key: .init("k"),
            selection: Binding(get: { value }, set: { value = $0 }),
            options: [16, 32, 64, 128], name: { "\($0) MB" }
        ).modifier(SettingsChoiceOverlay(choices: choices)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let open = try #require(window.target(for: .init("k"))?.action)
        open()
        #expect(choices.menu?.selected == 1)
        choices.select(3)
        #expect(value == 128)
        open()
        #expect(choices.menu?.selected == 3)
        window.resignKey()
        #expect(choices.menu == nil)
        #expect(value == 128)
    }

    @Test func hintsOnlyAppearWhileHoldingCommand() async throws {
        let hints = SettingsKeyHints()
        hints.update(.command)
        #expect(!hints.visible)
        hints.update([])
        try await Task.sleep(for: .milliseconds(400))
        #expect(!hints.visible)
        hints.update(.command)
        for _ in 0..<50 where !hints.visible { try await Task.sleep(for: .milliseconds(20)) }
        #expect(hints.visible)
        hints.update(.shift)
        #expect(!hints.visible)
    }

    @Test func shortcutTargetsFollowTheCurrentPageAndEnabledState() throws {
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 544, height: 160),
                                    styleMask: .titled, backing: .buffered, defer: false)
        var selected = SettingsTab.general
        let host = NSHostingView(rootView: VStack {
            SettingsTabBar(selection: Binding(get: { selected }, set: { selected = $0 }))
            SettingsButton(key: .init("r")) {} label: { Text("Restore Defaults") }.disabled(true)
        })
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for (index, tab) in SettingsTab.allCases.enumerated() {
            let action = try #require(window.target(for: .tab(index))?.action)
            action()
            #expect(selected == tab)
        }
        #expect(window.target(for: .init("r")) == nil)
        host.isHidden = true
        #expect(window.target(for: .tab(0)) == nil)
        host.isHidden = false
        window.contentView = nil
        #expect(window.target(for: .tab(0)) == nil)
    }

    @Test func recorderRemainsAccessibleAndResumesShortcutsOnRemoval() throws {
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 50),
                              styleMask: .titled, backing: .buffered, defer: false)
        var states: [Bool] = []
        let host = NSHostingView(rootView: HotkeyRecorderView(
            key: .init("k"), chord: .constant(SettingsStore.defaultAllWindowsChord),
            conflictingChord: SettingsStore.defaultCurrentAppChord,
            onRecordingChanged: { states.append($0) }
        ))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let recorder = try #require(findRecorder(in: host))
        #expect(recorder.focusRingType == .none)
        #expect(recorder.accessibilityRole() == .button)
        #expect(recorder.accessibilityValue() as? String == "⌘Tab")
        #expect(window.target(for: .init("k")) === recorder)
        window.target(for: .init("k"))?.action?()
        #expect(recorder.isRecording)
        func pressTabShortcut(repeated: Bool) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "2",
                charactersIgnoringModifiers: "2", isARepeat: repeated, keyCode: 19
            ))
            #expect(window.performKeyEquivalent(with: event))
        }
        try pressTabShortcut(repeated: true)
        #expect(recorder.isRecording)
        try pressTabShortcut(repeated: false)
        #expect(recorder.chord.keyCode == 19)
        #expect(!recorder.isRecording)
        #expect(recorder.accessibilityPerformPress())
        window.contentView = nil
        #expect(!recorder.isRecording)
        #expect(states == [true, false, true, false])
    }

    private func findRecorder(in view: NSView) -> HotkeyRecorderNSView? {
        if let recorder = view as? HotkeyRecorderNSView { return recorder }
        for child in view.subviews {
            if let recorder = findRecorder(in: child) { return recorder }
        }
        return nil
    }
}
