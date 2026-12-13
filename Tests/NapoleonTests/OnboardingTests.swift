import AppKit
import Testing
@testable import Napoleon

@MainActor
struct OnboardingTests {
    @Test func firstRunCanDeferWithoutChangingShortcuts() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.allWindowsChord = Chord(keyCode: 49, modifiers: UInt(CGEventFlags.maskAlternate.rawValue))
            #expect(settings.initialGuideStep(accessibilityTrusted: false) == .welcome)
            settings.dismissGuide()
            let next = SettingsStore(defaults: defaults)
            #expect(next.initialGuideStep(accessibilityTrusted: false) == nil)
            #expect(next.allWindowsChord.displayString == "⌥Space")
            #expect(next.allWindowsChord.modifierDisplayString == "⌥")
            #expect(next.allWindowsChord.keyDisplayString == "Space")
        }
    }

    @Test func existingUsersDoNotGetAnUnexpectedGuideAfterAnUpgradeOrRevocation() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            #expect(settings.initialGuideStep(accessibilityTrusted: true) == nil)
            #expect(SettingsStore(defaults: defaults).initialGuideStep(accessibilityTrusted: false) == nil)
        }
    }

    @Test func systemRelaunchResumesPermissionSetupUntilDismissed() throws {
        try withDefaults { defaults in
            SettingsStore(defaults: defaults).resumeGuideAfterRestart()
            let next = SettingsStore(defaults: defaults)
            #expect(next.initialGuideStep(accessibilityTrusted: false) == .permissions)
            #expect(next.initialGuideStep(accessibilityTrusted: true) == .permissions)
            next.dismissGuide()
            #expect(SettingsStore(defaults: defaults).initialGuideStep(accessibilityTrusted: true) == nil)
        }
    }

    @Test func instructionsRequireALiveListenerButNotPreviews() {
        var trusted = true
        let permissions = PermissionsManager { (trusted, false) }
        for state in [HotkeyManager.State.stopped, .starting, .delayed, .unavailable, .running] {
            permissions.hotkeyState = state
            let page = OnboardingStep.shortcuts.available(canSwitch: permissions.canSwitch)
            #expect(page == (state == .running ? .shortcuts : .permissions))
        }
        trusted = false
        permissions.refresh()
        #expect(OnboardingStep.shortcuts.available(canSwitch: permissions.canSwitch) == .permissions)
        #expect(OnboardingStep.welcome.available(canSwitch: permissions.canSwitch) == .welcome)
    }

    @Test func guideTracksChangesAlongsideAnOpenSettingsWindow() {
        var access: PermissionsManager.Access = (true, false)
        let permissions = PermissionsManager { access }
        var updates = [Bool]()
        var refreshes = 0
        permissions.onPreviewsGranted = { refreshes += 1 }
        permissions.start { updates.append($0) }
        defer { permissions.stop() }

        #expect(!permissions.isPolling)
        permissions.setVisible(true, for: .onboarding)
        #expect(permissions.isPolling)
        permissions.setVisible(true, for: .permissions)
        permissions.setVisible(false, for: .onboarding)
        #expect(permissions.isPolling)
        permissions.setVisible(false, for: .permissions)
        #expect(!permissions.isPolling)
        access.screenRecording = true
        permissions.setVisible(true, for: .onboarding)
        #expect(permissions.screenRecordingGranted)
        permissions.refresh()
        #expect(refreshes == 1)
        #expect(!permissions.isPolling)
        #expect(updates == [true])
    }

    private func withDefaults(_ run: (UserDefaults) -> Void) throws {
        let domain = "NapoleonTests.QuickStart.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        run(defaults)
    }
}
