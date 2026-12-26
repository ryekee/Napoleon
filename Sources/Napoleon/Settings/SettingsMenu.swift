import AppKit
import SwiftUI

/// 同一时刻只有一个菜单接收按键。浏览时只移动高亮，确认时才写回偏好。
@MainActor @Observable
final class SettingsChoices {
    struct Menu {
        let key: SettingsKey
        let title: LocalizedStringKey
        let labels: [String]
        let selected: Int?
        let choose: (Int) -> Void
    }

    private(set) var menu: Menu?
    var highlighted = 0
    var commandDown = false

    func present(_ menu: Menu) {
        guard !menu.labels.isEmpty else { return }
        highlighted = menu.selected ?? 0
        commandDown = NSEvent.modifierFlags.contains(.command)
        self.menu = menu
    }

    func dismiss() { menu = nil }

    func select(_ index: Int) {
        guard let menu, menu.labels.indices.contains(index) else { return }
        dismiss()
        if index != menu.selected { menu.choose(index) }
    }

    // ⌘B → 2 与按住 ⌘ 连按 B、2 等价。菜单收起后 ⌘ 数字继续用来切页。
    func handle(_ event: NSEvent) -> Bool {
        guard let menu, event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == [] || modifiers == .command else { return false }
        let input = event.charactersIgnoringModifiers ?? ""
        if let number = Int(input) {
            if !event.isARepeat { select(number - 1) }
            return true
        }
        if SettingsKey(event: event) == menu.key {
            if !event.isARepeat { dismiss() }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.specialKey {
        case .upArrow: highlighted = max(0, highlighted - 1)
        case .downArrow: highlighted = min(menu.labels.count - 1, highlighted + 1)
        case .home: highlighted = 0
        case .end: highlighted = menu.labels.count - 1
        default:
            switch input {
            case "\r", "\u{3}", " ":
                if !event.isARepeat { select(highlighted) }
            case "\u{1b}": dismiss()
            case "\t": dismiss(); return false
            default: return false
            }
        }
        return true
    }
}

struct SettingsMenu<Value: Hashable>: View {
    let title: LocalizedStringKey
    let key: SettingsKey
    @Binding var selection: Value
    let options: [Value]
    let name: (Value) -> String
    @Environment(SettingsChoices.self) private var choices
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    private var expanded: Bool { choices.menu?.key == key }

    var body: some View {
        SettingsButton(key: key, position: .beforeControl) {
            focused = true
            choices.present(.init(key: key, title: title, labels: options.map(name),
                                  selected: options.firstIndex(of: selection)) { [options, binding = $selection] index in
                binding.wrappedValue = options[index]
            })
        } label: {
            SettingsMenuLabel(name: name(selection)).frame(width: SettingsKeycap.menuWidth)
        }
        .keycapButton(expanded ? .selected : .standard, focus: $focused)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: name(selection)))
        .anchorPreference(key: ChoiceAnchor.self, value: .bounds) { expanded ? $0 : nil }
        .onChange(of: enabled) { if !enabled && expanded { choices.dismiss() } }
        .onDisappear { if expanded { choices.dismiss() } }
    }
}

private struct ChoiceAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// 画在设置窗口内，避免被滚动区裁剪，也不需要第二个抢焦点的窗口。
struct SettingsChoiceOverlay: ViewModifier {
    let choices: SettingsChoices

    func body(content: Content) -> some View {
        content
            .environment(choices)
            .accessibilityHidden(choices.menu != nil)
            .overlayPreferenceValue(ChoiceAnchor.self) { anchor in
                if let anchor, let menu = choices.menu {
                    GeometryReader { proxy in
                        let source = proxy[anchor]
                        Color.clear.contentShape(.rect)
                            .onTapGesture { choices.dismiss() }
                            .accessibilityHidden(true)
                        ChoiceList(menu: menu, choices: choices)
                            .position(ChoiceList.center(for: source, count: menu.labels.count, in: proxy.size))
                    }
                }
            }
    }
}

private struct ChoiceList: View {
    let menu: SettingsChoices.Menu
    let choices: SettingsChoices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var reading: Int?

    private static let width: CGFloat = 180
    private static let inset: CGFloat = 7
    private static let spacing: CGFloat = 5

    static func center(for source: CGRect, count: Int, in size: CGSize) -> CGPoint {
        let height = CGFloat(count) * (SettingsKeycap.height + SettingsKeycap.depth + spacing) - spacing + 2 * inset
        let below = source.maxY + spacing
        let top = below + height + inset <= size.height ? below : source.minY - height - spacing
        let x = min(size.width - width - inset, max(inset, source.maxX - width))
        let y = min(size.height - height - inset, max(inset, top))
        return CGPoint(x: x + width / 2, y: y + height / 2)
    }

    var body: some View {
        let tray = RoundedRectangle(cornerRadius: SettingsKeycap.radius + Self.inset, style: .continuous)
        VStack(spacing: Self.spacing) {
            ForEach(menu.labels.indices, id: \.self) { index in
                row(index)
            }
        }
        .padding(Self.inset)
        .frame(width: Self.width)
        .background {
            tray.fill(SettingsPalette.surface)
                .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            tray.strokeBorder(SettingsPalette.ink.opacity(0.13), lineWidth: 0.5)
        }
        .fontDesign(.rounded)
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(menu.title))
        .accessibilityAction(.escape) { choices.dismiss() }
        .onAppear { reading = choices.highlighted }
        .onChange(of: choices.highlighted) { reading = choices.highlighted }
    }

    private func row(_ index: Int) -> some View {
        let selected = menu.selected == index
        let active = choices.highlighted == index
        let number = String(index + 1)
        let hint = choices.commandDown ? "⌘" + number : number
        return Button {
            choices.select(index)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(SettingsPalette.accent)
                    .frame(width: 12)
                    .opacity(selected ? 1 : 0)
                Text(verbatim: menu.labels[index]).lineLimit(1)
                Spacer(minLength: 4)
                SettingsShortcutBadge(label: hint)
            }
            .padding(.horizontal, 9)
        }
        .buttonStyle(KeycapButtonStyle(highlighted: active, emphasis: active ? .selected : .standard))
        .onHover { if $0 { choices.highlighted = index } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: active)
        .accessibilityLabel(Text(verbatim: menu.labels[index]))
        .accessibilityHint(Text(verbatim: hint))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityFocused($reading, equals: index)
    }
}
