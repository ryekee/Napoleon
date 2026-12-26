import NapoleonCore
import SwiftUI

enum OnboardingStep: String, CaseIterable {
    case welcome, permissions, shortcuts

    func available(canSwitch: Bool) -> Self {
        self == .shortcuts && !canSwitch ? .permissions : self
    }
}

struct OnboardingView: View {
    static let size = CGSize(width: 560, height: 480)

    @State var step: OnboardingStep
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionsManager
    let onPermissionPage: (Bool) -> Void
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requestedAccessibility = false
    @State private var requestedPreviews = false

    private var page: OnboardingStep { step.available(canSwitch: permissions.canSwitch) }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case .welcome: welcome
                case .permissions: access
                case .shortcuts: shortcuts
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 38)
            .padding(.top, 18)
            .multilineTextAlignment(.center)
            .transition(.opacity)
            footer
                .padding(.horizontal, 26)
                .frame(height: 74)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            RadialGradient(colors: [SettingsPalette.tint.opacity(0.10), .clear], center: .top,
                           startRadius: 0, endRadius: 290)
        }
        .background(SettingsPalette.canvas)
        .fontDesign(.rounded)
        .tint(SettingsPalette.tint)
        .focusEffectDisabled()
        .onChange(of: page, initial: true) { _, newPage in
            onPermissionPage(newPage == .permissions)
        }
        .onExitCommand(perform: close)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 26, weight: .bold))
            .accessibilityAddTraits(.isHeader)
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Image(nsImage: SettingsWindowController.appIcon)
                .resizable().frame(width: 88, height: 88)
                .accessibilityHidden(true)
            heading("Welcome to Napoleon")
                .padding(.top, 8)
            Text(String(format: String(localized: "Napoleon uses %@ to switch between individual windows, even in the same app."),
                        settings.allWindowsChord.displayString))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .frame(maxWidth: 410)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            ExampleSwitcher(includePinyin: settings.pinyinSearchEnabled)
                .padding(.top, 24)
        }
    }

    private var access: some View {
        VStack(spacing: 16) {
            heading("Set up permissions")
            Group {
                if permissions.accessibilityTrusted && permissions.screenRecordingGranted {
                    Text("Both permissions are on. You can change them in System Settings.")
                } else {
                    Text("Turn on Napoleon in System Settings. Return here to check your access.")
                }
            }
            .foregroundStyle(SettingsPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)
            SettingsCard {
                permissionRow(
                    "Accessibility (required)", icon: .accessibility, emphasis: .prominent,
                    description: "Used to handle shortcuts and to list and focus windows.",
                    granted: permissions.accessibilityTrusted, requested: $requestedAccessibility,
                    request: permissions.requestAccessibilityAccess, openSettings: permissions.openAccessibilitySettings
                )
                SettingsDivider().padding(.leading, 54)
                permissionRow(
                    "Screen Recording (optional)", icon: .monitor,
                    description: "See previews and find windows on other desktops. Previews stay on this Mac. Skip to use app icons.",
                    granted: permissions.screenRecordingGranted, requested: $requestedPreviews,
                    request: permissions.requestScreenRecordingAccess, openSettings: permissions.openScreenRecordingSettings
                )
            }
            accessStatus
                .font(.callout)
                .frame(minHeight: 34)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionRow(
        _ title: LocalizedStringKey, icon: SettingsIcon, emphasis: SettingsKeycap.Emphasis = .standard,
        description: LocalizedStringKey,
        granted: Bool, requested: Binding<Bool>, request: @escaping () -> Void, openSettings: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            icon.badge
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(description).foregroundStyle(SettingsPalette.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if granted {
                Label {
                    Text("Granted").fontWeight(.medium)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else {
                Button {
                    if requested.wrappedValue {
                        openSettings()
                    } else {
                        settings.resumeGuideAfterRestart()
                        requested.wrappedValue = true
                        request()
                    }
                } label: {
                    Text(requested.wrappedValue ? LocalizedStringKey("Open System Settings") : "Request Access")
                        .frame(minWidth: 92)
                        .padding(.horizontal, 12)
                }
                .keycapButton(emphasis)
                .fixedSize()
                .accessibilityHint(Text(title))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var accessStatus: some View {
        if !permissions.accessibilityTrusted {
            Text("If Napoleon isn’t listed under Accessibility, click + and add it from Applications.")
                .foregroundStyle(.secondary)
        } else if permissions.canSwitch {
            if requestedPreviews && !permissions.screenRecordingGranted {
                Text("If macOS asks you to quit and reopen Napoleon, your setup will resume here.")
                    .foregroundStyle(.secondary)
            } else {
                Label {
                    Text("Shortcuts are ready")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        } else if permissions.hotkeyState == .unavailable || permissions.hotkeyState == .stopped {
            HStack {
                Text("Shortcuts unavailable. If retrying fails, restart Napoleon.")
                SettingsActionButton { permissions.refresh(retryUnavailable: true) } label: { Text("Retry Shortcuts") }
            }
        } else if permissions.hotkeyState == .delayed {
            Text("Shortcuts are still starting. Restart Napoleon if this continues.")
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text("Starting shortcuts…")
            }
        }
    }

    private var shortcuts: some View {
        let chord = settings.allWindowsChord
        return VStack(spacing: 18) {
            heading("Try switching windows")
            HStack(spacing: 10) {
                keycap(chord.modifierDisplayString)
                Text("+").font(.title3).foregroundStyle(.secondary)
                keycap(chord.keyDisplayString)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chord.displayString)
            Text(String(format: String(localized: "Hold %@ and press %@. Type to search or use the arrows, then release %@ to switch."),
                        chord.modifierDisplayString, chord.keyDisplayString, chord.modifierDisplayString))
                .font(.system(size: 14))
                .lineSpacing(2)
                .frame(maxWidth: 410)
                .fixedSize(horizontal: false, vertical: true)
            SettingsCard {
                tip("Return to the previous window", key: String(
                    format: String(localized: "Tap %@"), chord.displayString
                ))
                SettingsDivider()
                tip("Switch windows of current app", key: settings.currentAppChord.displayString)
                SettingsDivider()
                tip("Cancel", key: "Esc")
            }
            HStack(spacing: 6) {
                Image("MenuBarIcon").renderingMode(.template).accessibilityHidden(true)
                Text("Click Napoleon in the menu bar for Quick Start and Settings.")
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }
    }

    private func keycap(_ key: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsKeycap.radius * 2, style: .continuous)
        return Text(verbatim: key)
            .font(.system(size: 24, weight: .medium, design: .rounded))
            .padding(.horizontal, 16)
            .frame(minWidth: 60, minHeight: 54)
            .background {
                shape.fill(SettingsKeycap.edge(active: false)).offset(y: SettingsKeycap.depth * 2)
                shape.fill(SettingsPalette.surface)
                shape.fill(SettingsKeycap.face(active: false))
            }
    }

    private func tip(_ title: LocalizedStringKey, key: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(verbatim: key).fontWeight(.medium).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func go(_ next: OnboardingStep) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            step = next.available(canSwitch: permissions.canSwitch)
        }
    }

    private var footer: some View {
        HStack {
            if page == .welcome {
                Button("Not Now", action: close)
                    .keycapButton()
                    .help("Reopen Quick Start from the Napoleon menu bar icon.")
            } else {
                Button("Back") { go(page == .shortcuts ? .permissions : .welcome) }
                    .keycapButton()
            }
            Spacer()
            switch page {
            case .welcome:
                Button("Continue") { go(.permissions) }
                    .keyboardShortcut(.defaultAction)
                    .keycapButton(.prominent)
            case .permissions where !permissions.canSwitch:
                Button("Set Up Later", action: close)
                    .keycapButton()
                    .help("Reopen Quick Start from the Napoleon menu bar icon.")
            case .permissions:
                Button(permissions.screenRecordingGranted ? LocalizedStringKey("Continue") : "Continue with Icons") {
                    go(.shortcuts)
                }
                .keyboardShortcut(.defaultAction)
                .keycapButton(.prominent)
            case .shortcuts:
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .keycapButton(.prominent)
            }
        }
        .controlSize(.large)
        .overlay {
            HStack(spacing: 7) {
                ForEach(OnboardingStep.allCases, id: \.self) { item in
                    Circle().fill(item == page ? SettingsPalette.tint : .secondary.opacity(0.28))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// 只用合成的窗口名称。复用真实过滤逻辑，不访问桌面、注册快捷键或记录搜索诊断。
private struct ExampleSwitcher: View {
    let includePinyin: Bool
    @State private var query = ""

    private static let examples: [WindowInfo] = [
        (String(localized: "Finder"), "com.apple.finder", String(localized: "Downloads")),
        (String(localized: "Notes"), "com.apple.Notes", String(localized: "Shopping List")),
        ("Safari", "com.apple.Safari", String(localized: "Travel Guide"))
    ].enumerated().map { index, sample in
        WindowInfo(id: WindowID(index + 1), pid: 0, appName: sample.0, appBundleID: sample.1,
                   title: sample.2, pinyinAppName: PinyinTransformer.pinyin(for: sample.0),
                   pinyinTitle: PinyinTransformer.pinyin(for: sample.2))
    }

    private static let icons: [WindowID: NSImage] = {
        var icons = [WindowID: NSImage]()
        for item in examples {
            if let bundleID = item.appBundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                icons[item.id] = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        return icons
    }()

    var body: some View {
        let results = WindowFilter.search(Self.examples, query: query, includePinyin: includePinyin)
        let primary = query.isEmpty ? Self.examples[1].id : results.first?.id
        VStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(includePinyin ? LocalizedStringKey("Try “shop” in these sample windows") : "Search sample windows", text: $query)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.leading)
                    .disableAutocorrection(true)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .quietHighlight()
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(.white.opacity(0.11), in: .capsule)
            .quietHighlight(radius: 16)
            HStack(spacing: 10) {
                if results.isEmpty {
                    Text("No matching windows").foregroundStyle(.secondary)
                } else {
                    ForEach(results) { item in
                        Button {
                            query = query == item.title ? "" : item.title
                        } label: {
                            VStack(spacing: 3) {
                                if let icon = Self.icons[item.id] {
                                    Image(nsImage: icon).resizable().frame(width: 48, height: 48)
                                        .accessibilityHidden(true)
                                }
                                Text(verbatim: item.title).font(.headline)
                                Text(verbatim: item.appName).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 138, height: 100)
                            .background(.white.opacity(item.id == primary ? 0.17 : 0.04),
                                        in: .rect(cornerRadius: 14))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .quietHighlight(radius: 14)
                    }
                }
            }
            .frame(height: 100)
        }
        .padding(14)
        .frame(width: 464)
        .environment(\.colorScheme, .dark)
        .background(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.13)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 25))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 5)
    }
}
