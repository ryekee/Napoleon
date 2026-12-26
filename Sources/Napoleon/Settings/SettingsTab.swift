import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, permissions, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .appearance: String(localized: "Appearance")
        case .permissions: String(localized: "Permissions")
        case .about: String(localized: "About")
        }
    }

    var icon: SettingsIcon {
        switch self {
        case .general: .settings
        case .appearance: .appearance
        case .permissions: .shield
        case .about: .info
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    let keyHints = SettingsKeyHints()
    let choices = SettingsChoices()
    @Published var tab: SettingsTab = .general
}

struct SettingsTabBar: View {
    @Binding var selection: SettingsTab
    @FocusState private var focus: SettingsTab?
    @State private var hover: SettingsTab?
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element.id) { index, tab in
                let selected = tab == selection
                SettingsButton(key: .tab(index), position: .tab) {
                    selection = tab
                } label: {
                    VStack(spacing: 4) {
                        tab.icon.image(size: 22)
                            .saturation(selected ? 1 : 0.35)
                            .opacity(selected ? 1 : 0.65)
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? SettingsPalette.accent : SettingsPalette.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(selected ? SettingsPalette.tint.opacity(0.13)
                                  : Color.primary.opacity(activeState == .key && focus == tab ? 0.075 : hover == tab ? 0.05 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .focused($focus, equals: tab)
                .onHover { inside in
                    if inside { hover = tab }
                    else if hover == tab { hover = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
            }
        }
        .onChange(of: selection, initial: true) { focus = selection }
    }
}
