import SwiftUI

/// 设置窗口由每一行决定上下留白。菜单栏和首次引导继续使用紧凑卡片。
struct SettingsLayout {
    static let sectionGap: CGFloat = 22
    static let headingGap: CGFloat = 10
    static let rowHeight: CGFloat = 54
    static let inset: CGFloat = 16
    static let detailInset: CGFloat = 15

    let cardPadding: CGFloat
    let dividerPadding: CGFloat
    let iconSize: CGFloat
    let iconGap: CGFloat
    var labelInset: CGFloat { iconSize + iconGap }

    static let window = Self(cardPadding: 0, dividerPadding: 0, iconSize: 20, iconGap: 12)
    static let compact = Self(cardPadding: 14, dividerPadding: 10, iconSize: 19, iconGap: 10)
}

extension EnvironmentValues {
    @Entry var settingsLayout = SettingsLayout.compact
}

extension View {
    func settingsRow(detail: Bool = false) -> some View {
        padding(.vertical, detail ? SettingsLayout.detailInset : 12)
            .frame(minHeight: SettingsLayout.rowHeight)
    }
}

/// Muted amber on paper, warm gold on graphite.
enum SettingsPalette {
    static let canvas = adaptive(light: 0xF6F5F3, dark: 0x161618)
    static let ink = adaptive(light: 0x000000, dark: 0xFFFFFF)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x232325)
    static let secondary = adaptive(light: 0x686560, dark: 0xB9B6B0)
    static let accent = adaptive(light: 0x99500A, dark: 0xFFBC5F)
    static let tint = adaptive(light: 0xBF6C12, dark: 0xF5A738)
    static let gold = adaptive(light: 0xF6B955, dark: 0xF1AE46)
    static let goldEdge = adaptive(light: 0xBF6C12, dark: 0xA65A0A)
    static let goldInk = Color(red: 0.25, green: 0.13, blue: 0.02)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

enum SettingsIcon: String, CaseIterable {
    case settings, appearance, shield, info, globe, search, accessibility, monitor, download, clock, images, activity
    case windows = "app-windows"
    case window = "app-window"

    func image(size: CGFloat = 19) -> some View {
        Image("settings-\(rawValue)")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    var badge: some View {
        image(size: 25)
            .frame(width: 42, height: 42)
            .background(SettingsPalette.tint.opacity(0.09), in: .rect(cornerRadius: 12))
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.settingsLayout) private var layout
    var verticalInset: CGFloat?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsLayout.inset)
            .padding(.vertical, verticalInset ?? layout.cardPadding)
            .background {
                shape.fill(SettingsPalette.surface)
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.045), radius: 6, y: 2)
            }
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.08), lineWidth: 0.5))
    }
}

struct SettingsDivider: View {
    @Environment(\.settingsLayout) private var layout
    @Environment(\.displayScale) private var scale
    var alignToLabel = false

    var body: some View {
        Rectangle().fill(.primary.opacity(0.10)).frame(height: 1 / scale)
            .padding(.leading, alignToLabel ? layout.labelInset : 0)
            .padding(.vertical, layout.dividerPadding)
            .accessibilityHidden(true)
    }
}

struct SettingsLabel: View {
    @Environment(\.settingsLayout) private var layout
    let title: LocalizedStringKey
    let icon: SettingsIcon

    init(_ title: LocalizedStringKey, icon: SettingsIcon) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: layout.iconGap) {
            icon.image(size: layout.iconSize)
            Text(title)
        }
    }
}

struct SettingsToggle: View {
    let title: LocalizedStringKey
    let icon: SettingsIcon?
    let key: SettingsKey
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, icon: SettingsIcon? = nil, key: SettingsKey, isOn: Binding<Bool>) {
        self.title = title
        self.icon = icon
        self.key = key
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: SettingsLayout.window.iconGap) {
                if let icon { icon.image(size: SettingsLayout.window.iconSize) }
                Text(title)
                Spacer(minLength: 8)
            }
            .settingsRow()
        }
        .settingsKey(key, position: .toggle) { isOn.toggle() }
    }
}

struct SettingsBrand<Status: View>: View {
    @ViewBuilder let status: () -> Status

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: SettingsWindowController.appIcon)
                .resizable().interpolation(.high).frame(width: 52, height: 52)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "Napoleon").font(.system(size: 16, weight: .semibold))
                status().font(.system(size: 12.5)).foregroundStyle(SettingsPalette.secondary)
            }
        }
    }
}

/// Retain the keyboard focus chain, replacing the system halo with an in-place fill.
private struct QuietHighlight: ViewModifier {
    let radius: CGFloat
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let keyboardFocus = focused && activeState == .key
        content
            .focused($focused)
            .focusEffectDisabled()
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(SettingsPalette.tint.opacity(!enabled ? 0 : keyboardFocus ? 0.13 : hovering ? 0.075 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            }
            .onHover { hovering = $0 }
    }
}

extension View {
    func quietHighlight(radius: CGFloat = 8) -> some View {
        modifier(QuietHighlight(radius: radius))
    }
}

struct SettingsActionButton<Label: View>: View {
    var width: CGFloat = 148
    var key: SettingsKey? = nil
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        SettingsButton(key: key, action: action) {
            label().frame(width: width)
        }
        .keycapButton()
    }
}

/// 与 AppKit 快捷键录制器共用键面的尺寸与颜色。
enum SettingsKeycap {
    enum Emphasis { case standard, selected, prominent }

    static let radius: CGFloat = 6
    static let depth: CGFloat = 1.5
    static let height: CGFloat = 25
    static let menuWidth: CGFloat = 132
    static let font = Font.system(size: 12.5, weight: .medium)

    static func face(active: Bool) -> Color {
        active ? SettingsPalette.tint.opacity(0.14) : SettingsPalette.ink.opacity(0.065)
    }

    static func edge(active: Bool) -> Color {
        active ? SettingsPalette.tint.opacity(0.34) : SettingsPalette.ink.opacity(0.18)
    }
}

/// 快速入门和菜单栏的只读按键。保留键帽厚度，不加入按钮的焦点链。
struct ShortcutKeycap: View {
    enum Size { case compact, regular, large }

    let key: String
    let size: Size

    var body: some View {
        let large = size == .large
        let compact = size == .compact
        let scale: CGFloat = large ? 2 : 1
        let shape = RoundedRectangle(cornerRadius: SettingsKeycap.radius * scale, style: .continuous)
        Text(verbatim: key)
            .font(.system(size: large ? 24 : 13, weight: .medium, design: .rounded))
            .padding(.horizontal, large ? 16 : compact ? 4 : 7)
            .frame(minWidth: large ? 60 : compact ? 21 : 26, minHeight: large ? 54 : SettingsKeycap.height)
            .background {
                shape.fill(SettingsKeycap.edge(active: false)).offset(y: SettingsKeycap.depth * scale)
                shape.fill(SettingsPalette.surface)
                shape.fill(SettingsKeycap.face(active: false))
            }
    }
}

/// 焦点绑定在控件上。键盘和鼠标共用同一套键面反馈。
private struct SettingsControlFeedback<Style: ButtonStyle>: ViewModifier {
    var focus: FocusState<Bool>.Binding?
    let style: (Bool) -> Style
    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let binding = focus ?? $focused
        let highlighted = enabled && (hovering || (binding.wrappedValue && activeState == .key))
        content
            .buttonStyle(style(highlighted))
            .focused(binding)
            .focusEffectDisabled()
            .onHover { hovering = $0 }
            .opacity(enabled ? 1 : 0.48)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
    }
}

extension View {
    func keycapButton(_ emphasis: SettingsKeycap.Emphasis = .standard,
                      focus: FocusState<Bool>.Binding? = nil) -> some View {
        modifier(SettingsControlFeedback(focus: focus) { KeycapButtonStyle(highlighted: $0, emphasis: emphasis) })
    }
}

struct KeycapButtonStyle: ButtonStyle {
    let highlighted: Bool
    let emphasis: SettingsKeycap.Emphasis
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let active = highlighted || configuration.isPressed
        let selected = emphasis == .selected
        let prominent = emphasis == .prominent
        let large = controlSize == .large
        let shape = RoundedRectangle(cornerRadius: SettingsKeycap.radius, style: .continuous)
        configuration.label
            .font(large ? .system(size: 13, weight: .medium) : SettingsKeycap.font)
            .fontWeight(prominent ? .semibold : nil)
            .foregroundStyle(prominent ? SettingsPalette.goldInk : active || selected ? SettingsPalette.accent : .primary)
            .padding(.horizontal, large ? 12 : 0)
            .frame(minWidth: large ? 72 : nil)
            .frame(height: large ? 29 : SettingsKeycap.height)
            .background {
                if prominent {
                    shape.fill(SettingsPalette.gold.gradient)
                    shape.fill(.white.opacity(active ? 0.22 : 0))
                } else {
                    shape.fill(SettingsPalette.surface)
                    shape.fill(SettingsKeycap.face(active: active || selected))
                    if selected { shape.fill(SettingsPalette.tint.opacity(active ? 0.16 : 0.07)) }
                }
            }
            .offset(y: configuration.isPressed ? SettingsKeycap.depth : 0)
            .background {
                shape.fill(prominent ? SettingsPalette.goldEdge : SettingsKeycap.edge(active: active || selected))
                    .offset(y: SettingsKeycap.depth)
            }
            .padding(.bottom, SettingsKeycap.depth)
            .contentShape(.rect)
            .compositingGroup()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: configuration.isPressed)
    }
}

struct SettingsMenuLabel: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
    }
}

struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
        }
        .modifier(SettingsControlFeedback { SwitchButtonStyle(isOn: configuration.isOn, highlighted: $0) })
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }

    private struct SwitchButtonStyle: ButtonStyle {
        let isOn: Bool
        let highlighted: Bool

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 10) {
                configuration.label
                SwitchTrack(isOn: isOn, highlighted: highlighted, pressed: configuration.isPressed)
            }
            .contentShape(.rect)
        }
    }

    private struct SwitchTrack: View {
        let isOn: Bool
        let highlighted: Bool
        let pressed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let active = highlighted || pressed
            let track = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let thumb = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
            let grip = active ? SettingsPalette.accent : SettingsPalette.secondary
            track.fill(isOn ? SettingsPalette.tint : .primary.opacity(scheme == .dark ? 0.25 : 0.15))
                .overlay(track.strokeBorder(.black.opacity(0.09), lineWidth: 0.75))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    HStack(spacing: 2) {
                        ForEach(0..<3) { _ in
                            Capsule().fill(grip.opacity(active ? 0.8 : 0.38)).frame(width: 1, height: 8)
                        }
                    }
                    .frame(width: 22, height: 18)
                    .background {
                        thumb.fill(SettingsPalette.surface)
                        if active { thumb.fill(SettingsPalette.tint.opacity(0.18)) }
                    }
                    .offset(y: pressed ? SettingsKeycap.depth : 0)
                    .background {
                        thumb.fill(SettingsPalette.surface)
                            .overlay(thumb.fill(.black.opacity(0.17)))
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                            .offset(y: SettingsKeycap.depth)
                    }
                    .offset(y: -0.5)
                    .padding(.horizontal, 2.5)
                }
                .frame(width: 46, height: 24)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOn)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: pressed)
        }
    }
}
