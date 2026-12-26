import SwiftUI

struct MenuBarView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionsManager
    @ObservedObject var updateChecker: UpdateChecker
    let dismiss: () -> Void
    let onOpenSettings: () -> Void
    let onOpenGuide: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                SettingsBrand { versionStatus }
                Spacer(minLength: 0)
                UpdateCheckButton(checker: updateChecker, identifierPrefix: "menu", beforeShowingOffer: dismiss)
            }
            if case .failed(let message) = updateChecker.status {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(SettingsPalette.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(3)
                    .help(message)
            }
            permissionAction
            SettingsCard {
                shortcut("All windows", icon: .windows, chord: settings.allWindowsChord)
                SettingsDivider()
                shortcut("Current app", icon: .window, chord: settings.currentAppChord)
            }
            actions
        }
        .padding(16)
        .frame(width: 342)
        .fixedSize(horizontal: false, vertical: true)
        .background(SettingsPalette.canvas)
        .font(.system(size: 13.5, weight: .medium))
        .fontDesign(.rounded)
        .tint(SettingsPalette.tint)
        .focusEffectDisabled()
        .onExitCommand(perform: dismiss)
        .onChange(of: updateChecker.status) { previous, current in
            // 手动检查成功时让出位置给 Sparkle，后台检查不打断菜单操作。
            if previous == .checking, case .available = current { dismiss() }
        }
    }

    @ViewBuilder private var versionStatus: some View {
        switch updateChecker.status {
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Checking…")
            }
        case .upToDate:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text("Up to date")
            }
        case .available(let version):
            Text(verbatim: "\(updateChecker.currentVersion) → \(version)")
                .monospacedDigit().foregroundStyle(SettingsPalette.accent)
                .accessibilityLabel(Text("Napoleon \(version) available"))
        case .idle, .failed:
            Text(verbatim: "\(updateChecker.currentVersion) (\(updateChecker.currentBuild))")
                .monospacedDigit()
                .accessibilityLabel(Text("Version \(updateChecker.currentVersion) (build \(updateChecker.currentBuild))"))
        }
    }

    @ViewBuilder private var permissionAction: some View {
        if !permissions.accessibilityTrusted {
            permissionButton("Enable Accessibility", icon: .accessibility, action: permissions.openAccessibilitySettings)
        } else if permissions.hotkeyState == .delayed {
            Text("Shortcuts are still starting. Restart Napoleon if this continues.")
                .font(.callout).foregroundStyle(SettingsPalette.accent)
                .fixedSize(horizontal: false, vertical: true)
        } else if permissions.hotkeyState == .unavailable {
            Button {
                permissions.refresh(retryUnavailable: true)
            } label: {
                SettingsLabel("Retry Shortcuts", icon: .activity).frame(maxWidth: .infinity)
            }
            .keycapButton(.prominent)
        } else if !permissions.screenRecordingGranted {
            permissionButton("Enable Window Previews…", icon: .monitor, action: permissions.openScreenRecordingSettings)
        }
    }

    private func permissionButton(_ title: LocalizedStringKey, icon: SettingsIcon,
                                  action: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            action()
        } label: {
            SettingsLabel(title, icon: icon).frame(maxWidth: .infinity)
        }
        .keycapButton(.selected)
    }

    private func shortcut(_ title: LocalizedStringKey, icon: SettingsIcon, chord: Chord) -> some View {
        let keys = chord.keycapLabels
        return HStack(spacing: 6) {
            SettingsLabel(title, icon: icon)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(keys.indices, id: \.self) { index in
                    ShortcutKeycap(key: keys[index], size: keys.count > 4 ? .compact : .regular)
                }
            }
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: chord.displayString))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
                onOpenSettings()
            } label: {
                SettingsLabel("Settings", icon: .settings).frame(maxWidth: .infinity)
            }
            .keyboardShortcut(",", modifiers: .command)
            .keycapButton()
            .accessibilityIdentifier("menu.settings")
            Button {
                dismiss()
                onOpenGuide()
            } label: {
                SettingsLabel("Quick Start", icon: .info)
                    .fixedSize().padding(.horizontal, 9).frame(maxWidth: .infinity)
            }
            .keycapButton()
            .accessibilityIdentifier("menu.quickStart")
            Button {
                dismiss()
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power").font(.system(size: 13, weight: .semibold)).frame(width: 36)
            }
            .keycapButton()
            .keyboardShortcut("q", modifiers: .command)
            .accessibilityLabel("Quit Napoleon")
            .accessibilityIdentifier("menu.quit")
            .help("Quit Napoleon")
        }
    }
}
