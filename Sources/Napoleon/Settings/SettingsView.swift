import NapoleonCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionsManager
    @ObservedObject var loginItem: LoginItemController
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var diagnostics: DiagnosticsService
    @ObservedObject var aboutDiagnosticsPresentation: AboutDiagnosticsPresentation

    /// 「立即重启」失败时的原因（`nil` = 没失败过）。见 `relaunch()`。
    @State private var relaunchError: String?

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: $navigation.tab)
                .padding(.horizontal, SettingsLayout.sectionGap)
                .padding(.top, 31)
                .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsLayout.sectionGap) {
                    switch navigation.tab {
                    case .general: generalTab
                    case .appearance: appearanceTab
                    case .permissions: permissionsTab
                    case .about:
                        AboutView(updateChecker: updateChecker, diagnostics: diagnostics,
                                  presentation: aboutDiagnosticsPresentation)
                    }
                }
                .padding(.horizontal, SettingsLayout.sectionGap)
                .padding(.top, 8)
                .padding(.bottom, SettingsLayout.sectionGap)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(navigation.tab)
        }
        .environment(\.settingsLayout, .window)
        .environment(\.showSettingsKeys, navigation.keyHints.visible && navigation.choices.menu == nil)
        .modifier(SettingsChoiceOverlay(choices: navigation.choices))
        .background(SettingsPalette.canvas)
        .font(.system(size: 13.5, weight: .medium))
        .fontDesign(.rounded)
        .toggleStyle(SettingsSwitchStyle())
        .tint(SettingsPalette.tint)
        .focusEffectDisabled()
        .onAppear { refreshLiveState() }
    }

    // MARK: - 通用

    @ViewBuilder private var generalTab: some View {
        SettingsCard(verticalInset: SettingsLayout.inset) {
            HStack {
                SettingsBrand {
                    if permissions.canSwitch {
                        Text("Shortcuts are ready")
                    } else if !permissions.accessibilityTrusted || permissions.hotkeyState == .unavailable {
                        SettingsButton(key: .init("i")) { navigation.tab = .permissions } label: {
                            Label("Permissions", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(SettingsPalette.accent)
                        }
                        .buttonStyle(.plain)
                        .quietHighlight()
                    } else {
                        Text("Starting shortcuts…")
                    }
                }
                Spacer()
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }
                ))
                .settingsKey(.init("l")) { loginItem.setEnabled(!loginItem.isEnabled) }
            }
            if loginItem.requiresApproval {
                Text("Approve Napoleon in System Settings › General › Login Items.")
                    .font(.callout).foregroundStyle(SettingsPalette.accent).padding(.top, 8)
            }
            if let error = loginItem.lastError {
                Text("Could not change this setting: \(error)")
                    .font(.callout).foregroundStyle(.red).padding(.top, 8)
            }
        }

        VStack(spacing: SettingsLayout.headingGap) {
            HStack {
                Text("Hotkeys").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                SettingsButton(key: .init("r", .shift), position: .beforeControl) { settings.resetHotkeysToDefaults() } label: {
                    Text("Restore Defaults").padding(.horizontal, 10)
                }
                .keycapButton()
                .disabled(settings.hotkeysAreDefault)
            }
            .padding(.leading, 4)
            .padding(.trailing, SettingsLayout.inset)
            SettingsCard {
                shortcut("Switch all windows", icon: .windows, key: .init("k"),
                         chord: $settings.allWindowsChord,
                         conflict: settings.currentAppChord)
                SettingsDivider(alignToLabel: true)
                shortcut("Switch windows of current app", icon: .window, key: .init("k", .shift),
                         chord: $settings.currentAppChord,
                         conflict: settings.allWindowsChord)
            }
            .onChange(of: settings.allWindowsChord) { AppServices.shared.applyChords() }
            .onChange(of: settings.currentAppChord) { AppServices.shared.applyChords() }
        }

        VStack(alignment: .leading, spacing: SettingsLayout.headingGap) {
            Text("Scope").fontWeight(.semibold).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            SettingsCard {
                SettingsToggle("Include windows from other desktops", key: .init("d"),
                               isOn: $settings.scope.includeOtherSpaces)
                    .help("When off, only windows on the current desktop and full-screen apps are listed. Desktop windows always appear while you are in a full-screen space, so you can switch back.")
                SettingsDivider()
                SettingsToggle("Include minimized windows", key: .init("m", .shift),
                               isOn: $settings.scope.includeMinimized)
                SettingsDivider()
                SettingsToggle("Include windows of hidden apps", key: .init("h", .shift),
                               isOn: $settings.scope.includeHiddenApps)
            }
        }

        SettingsCard {
            SettingsToggle("Match Chinese names by Pinyin", icon: .search, key: .init("p"),
                           isOn: $settings.pinyinSearchEnabled)
                .help("Find localized app and window names by typing Pinyin — “f” matches “访达”.")
            SettingsDivider(alignToLabel: true)
            HStack {
                SettingsLabel("Interface language", icon: .globe)
                Spacer()
                SettingsMenu(title: "Interface language", key: .init("g"), selection: $settings.appLanguage,
                             options: AppLanguage.allCases, name: \.displayName)
            }
            .settingsRow()
            if languageNeedsRestart {
                SettingsDivider()
                HStack {
                    Text("Restart Napoleon to apply the new language.")
                        .font(.callout).foregroundStyle(SettingsPalette.accent)
                    Spacer()
                    SettingsActionButton(key: .init("l", .shift), action: relaunch) { Text("Relaunch Now") }
                }
                .settingsRow()
                if let relaunchError {
                    Text("Could not relaunch: \(relaunchError)").font(.callout).foregroundStyle(.red)
                        .padding(.bottom, SettingsLayout.detailInset)
                }
            }
        }
    }

    private func shortcut(_ title: LocalizedStringKey, icon: SettingsIcon, key: SettingsKey,
                          chord: Binding<Chord>, conflict: Chord) -> some View {
        HStack {
            SettingsLabel(title, icon: icon)
            Spacer()
            HotkeyRecorderView(key: key, chord: chord, conflictingChord: conflict) {
                AppServices.shared.setHotkeyRecording($0)
            }
            .frame(width: 150, height: 29)
            .modifier(SettingsKeyHint(key: key, position: .beforeControl))
            .accessibilityLabel(Text(title))
            .help("Click, then press a new combination. It must include ⌘/⌃/⌥. Press Esc to cancel.")
        }
        .settingsRow()
    }

    // MARK: - 外观

    @ViewBuilder private var appearanceTab: some View {
        SwitcherPreview(settings: settings)
        SettingsCard {
            HStack {
                Text("Card size")
                Spacer()
                CardSizeKeys(selection: $settings.cardSize)
                    .accessibilityIdentifier("appearance.cardSize")
            }
            .settingsRow()
            SettingsDivider()
            SettingsToggle("Group windows by application", key: .init("g"),
                           isOn: $settings.groupWindowsByApplication)
                .help("Applies to the all-windows switcher. The current-app shortcut always lists individual windows.")
            SettingsDivider()
            SettingsToggle("Show window titles", key: .init("t"),
                           isOn: $settings.showWindowTitle)
                .help("When off, cards show only the app name and become more compact.")
            SettingsDivider()
            SettingsToggle("Match system appearance", key: .init("a", .shift),
                           isOn: $settings.followSystemAppearance)
                .help("When off, the overlay is always dark.")
        }
        SwitcherBehaviorCard(settings: settings)
            .onChange(of: settings.thumbnailMaxCacheBytes) {
                AppServices.shared.thumbnails.setMaxCacheBytes(settings.thumbnailMaxCacheBytes)
            }
    }

    // MARK: - 权限

    @ViewBuilder private var permissionsTab: some View {
        SettingsCard(verticalInset: SettingsLayout.inset) {
            permissionHeader("Accessibility (required)", icon: .accessibility,
                             granted: permissions.accessibilityTrusted,
                             missing: "Not granted — Napoleon cannot work")
            SettingsDivider().padding(.vertical, SettingsLayout.detailInset)
            Text("Used to handle shortcuts and to list and focus windows.")
                .foregroundStyle(SettingsPalette.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if permissions.accessibilityTrusted && permissions.hotkeyState == .delayed {
                Text("Shortcuts are still starting. Restart Napoleon if this continues.")
                    .foregroundStyle(SettingsPalette.accent).padding(.top, 8)
            } else if permissions.accessibilityTrusted && permissions.hotkeyState == .unavailable {
                Text("Shortcuts unavailable. If retrying fails, restart Napoleon.")
                    .foregroundStyle(SettingsPalette.accent).padding(.top, 8)
            }
            HStack {
                Spacer()
                if permissions.accessibilityTrusted && permissions.hotkeyState == .unavailable {
                    SettingsActionButton(key: .init("t")) { permissions.refresh(retryUnavailable: true) } label: { Text("Retry Shortcuts") }
                }
                SettingsActionButton(key: .init("e"), action: permissions.openAccessibilitySettings) { Text("Open System Settings") }
                    .accessibilityHint(Text("Accessibility (required)"))
            }.padding(.top, SettingsLayout.inset)
        }

        SettingsCard(verticalInset: SettingsLayout.inset) {
            permissionHeader("Screen Recording (optional)", icon: .monitor,
                             granted: permissions.screenRecordingGranted,
                             missing: "Not granted — cards show app icons only")
            SettingsDivider().padding(.vertical, SettingsLayout.detailInset)
            Text("See previews and find windows on other desktops. Previews stay on this Mac. Skip to use app icons.")
                .foregroundStyle(SettingsPalette.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if !permissions.screenRecordingGranted {
                    SettingsActionButton(key: .init("r", .shift), action: permissions.requestScreenRecordingAccess) { Text("Request Access") }
                }
                SettingsActionButton(key: .init("r"), action: permissions.openScreenRecordingSettings) { Text("Open System Settings") }
                    .accessibilityHint(Text("Screen Recording (optional)"))
            }.padding(.top, SettingsLayout.inset)
        }

        if #available(macOS 15, *) {
            Text("macOS 15 and later re-asks for Screen Recording access periodically. If thumbnails disappear one day, check here.")
                .font(.system(size: 12)).foregroundStyle(SettingsPalette.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
        }
    }

    private func permissionHeader(_ title: LocalizedStringKey, icon: SettingsIcon, granted: Bool,
                                  missing: LocalizedStringKey) -> some View {
        HStack(spacing: SettingsLayout.window.iconGap) {
            icon.badge
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title).fontWeight(.semibold)
                    Spacer()
                    accessStatus(granted: granted, missing: missing)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    accessStatus(granted: granted, missing: missing)
                }
            }
        }
    }

    private func accessStatus(granted: Bool, missing: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : SettingsPalette.accent)
                .accessibilityHidden(true)
            Text(granted ? "Granted" : missing)
                .foregroundStyle(granted ? SettingsPalette.secondary : SettingsPalette.accent)
        }
        .font(.system(size: 12.5, weight: .medium))
    }

    /// 界面出现时刷新那些「系统才是事实来源」的状态——权限可能在设置窗口关着的时候被改过，
    /// 登录项也可能被用户直接在系统设置里关掉。
    private func refreshLiveState() {
        permissions.refresh()
        loginItem.refresh()
    }

    // MARK: - 语言切换需要重启

    /// 所选语言是否与**本进程启动时**的选择不同——不同就说明改过但还没重启，要提示。
    ///
    /// 曾经试图比较「本进程协商出的语言」与「系统首选语言」，那是错的：前者只可能是我们支持的
    /// 四种语言之一，后者是任意系统语言标签，在法语/韩语等系统上两者恒不相等，用户一打开设置就
    /// 看到一条永远消不掉、点了也没用的「需要重启」横幅。跟启动值比语义明确（「你改过吗」），
    /// 重启后天然相等，提示自动消失。
    private var languageNeedsRestart: Bool {
        settings.appLanguage != settings.launchLanguage
    }

    /// 重启 App：先请系统开一个新实例，**确认起来了**再终止当前实例——顺序反了或者不看错误，
    /// 都会留下「旧实例已死、新实例没起来」的空窗。Napoleon 是没有 Dock 图标的 agent，真出现
    /// 空窗用户完全看不出发生了什么（菜单栏图标也一起消失），只能自己回 Finder 重新打开。
    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                guard error == nil, app != nil else {
                    // 起不来（App 被改名/移动、被系统策略拒绝、translocation 等）——保持运行并
                    // 把原因显示出来，绝不在这种情况下自杀。
                    relaunchError = error?.localizedDescription ?? String(localized: "Could not start a new instance")
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }
}

struct SwitcherBehaviorCard: View {
    @ObservedObject var settings: SettingsStore

    /// 缩略图缓存上限的可选档位（字节）。做成固定档位而不是自由输入——这是个性能旋钮，
    /// 精确到字节没有意义，档位能防止用户填出 0 或者 4GB 这种极端值。
    private static let megabyte = 1024 * 1024
    private static let cacheOptions = [16, 32, 64, 128].map { $0 * megabyte }

    var body: some View {
        SettingsCard {
            let edgeHelp: LocalizedStringKey = "Click a card’s left or right edge to fill that half of the screen. Click the center to switch windows."
            SettingsToggle("Click card edges to tile windows", icon: .windows, key: .init("e"),
                           isOn: $settings.edgeTilingEnabled)
                .help(edgeHelp)
                .accessibilityHint(Text(edgeHelp))
                .accessibilityIdentifier("appearance.edgeTiling")
            if settings.edgeTilingEnabled {
                SettingsDivider(alignToLabel: true)
                appearanceSlider("Screen margin", icon: .monitor, value: $settings.edgeTilingMarginPixels,
                                 range: SettingsStore.edgeTilingMarginRange, step: 1, unit: "px", modifiers: .shift)
                    .settingsRow()
                    .accessibilityIdentifier("appearance.edgeTilingMargin")
            }
            SettingsDivider(alignToLabel: true)
            VStack(alignment: .leading, spacing: 4) {
                appearanceSlider("Display delay", icon: .clock, value: $settings.showDelayMs,
                                 range: 0...500, step: 25, unit: "ms")
                Text("Release sooner to switch to the previous window without showing the switcher.")
                    .font(.system(size: 12)).foregroundStyle(SettingsPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, SettingsLayout.window.labelInset)
            }
            .settingsRow(detail: true)
            SettingsDivider(alignToLabel: true)
            HStack {
                SettingsLabel("Thumbnail cache", icon: .images)
                Spacer()
                SettingsMenu(title: "Thumbnail cache", key: .init("k"), selection: $settings.thumbnailMaxCacheBytes,
                             options: Self.cacheOptions) { bytes in
                    "\(bytes / Self.megabyte) MB"
                }
                .help("A larger cache keeps more thumbnails ready when you switch back and forth, at the cost of memory.")
            }
            .settingsRow()
        }
    }

    private func appearanceSlider(_ title: LocalizedStringKey, icon: SettingsIcon, value: Binding<Int>,
                                  range: ClosedRange<Int>, step: Int, unit: String,
                                  modifiers: NSEvent.ModifierFlags = []) -> some View {
        let reading = "\(value.wrappedValue) \(unit)"
        return HStack(spacing: 12) {
            SettingsLabel(title, icon: icon)
            Spacer()
            Slider(value: Binding(
                get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }
            ), in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step)) { Text(title) }
            .labelsHidden().frame(width: 180).quietHighlight()
            .settingsKey(.init("←", modifiers), position: .beforeControl) {
                value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
            }
            .settingsKey(.init("→", modifiers), position: .afterControl) {
                value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
            }
            // 数值列同时为右侧键帽留位，显示提示时不移动滑杆。
            Text(verbatim: reading).monospacedDigit()
                .foregroundStyle(SettingsPalette.secondary).frame(width: 82, alignment: .trailing)
        }
        .frame(minHeight: SettingsLayout.rowHeight - 2 * SettingsLayout.detailInset)
    }
}

private struct CardSizeKeys: View {
    @Binding var selection: CardSizeOption
    @FocusState private var focus: CardSizeOption?

    var body: some View {
        let sizes = CardSizeOption.allCases
        HStack(spacing: 4) {
            ForEach(Array(sizes.enumerated()), id: \.element.id) { index, size in
                SettingsButton(key: .init(String(index + 1), .option)) {
                    focus = size
                    selection = size
                } label: {
                    Text(verbatim: size.displayName).frame(width: 64)
                }
                .keycapButton(selection == size ? .selected : .standard)
                .focused($focus, equals: size)
                .accessibilityAddTraits(selection == size ? .isSelected : [])
            }
        }
        .onMoveCommand { direction in
            guard direction == .left || direction == .right,
                  let current = sizes.firstIndex(of: focus ?? selection) else { return }
            let next = current + (direction == .left ? -1 : 1)
            guard sizes.indices.contains(next) else { return }
            focus = sizes[next]
            selection = sizes[next]
        }
    }
}
