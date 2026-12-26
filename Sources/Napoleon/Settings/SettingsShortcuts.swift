import AppKit
import SwiftUI

/// 提示键帽和窗口分发使用同一个键位定义。
struct SettingsKey: Equatable {
    let input: String
    let modifiers: NSEvent.ModifierFlags

    init(_ input: String, _ extra: NSEvent.ModifierFlags = []) {
        self.input = input
        modifiers = extra.union(.command)
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return nil }
        let extra = event.modifierFlags.intersection([.option, .shift, .control])
        switch event.specialKey {
        case .leftArrow: self.init("←", extra)
        case .rightArrow: self.init("→", extra)
        default:
            guard let input = event.characters(byApplyingModifiers: .command) ?? event.charactersIgnoringModifiers,
                  input.count == 1 else { return nil }
            self.init(input.lowercased(), extra)
        }
    }

    var label: String {
        (modifiers.contains(.control) ? "⌃" : "") +
        (modifiers.contains(.option) ? "⌥" : "") +
        (modifiers.contains(.shift) ? "⇧" : "") + "⌘" + input.uppercased()
    }

    static func tab(_ index: Int) -> Self { Self(String(index + 1)) }
}

@MainActor @Observable
final class SettingsKeyHints {
    private(set) var visible = false
    @ObservationIgnored private var pending: Task<Void, Never>?

    func update(_ modifiers: NSEvent.ModifierFlags) {
        guard modifiers.contains(.command) else { reset(); return }
        guard pending == nil, !visible else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.visible = true
            self?.pending = nil
        }
    }

    func reset() {
        pending?.cancel()
        pending = nil
        visible = false
    }
}

/// 只分发当前设置窗口中的操作。录制热键时，⌘ 数字等组合也要原样交给录制器。
final class SettingsWindow: NSWindow {
    var hints: SettingsKeyHints?
    weak var choices: SettingsChoices?
    fileprivate let targets = NSHashTable<SettingsKeyTarget>.weakObjects()

    private var recording: Bool { (firstResponder as? HotkeyRecorderNSView)?.isRecording == true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged, isKeyWindow, attachedSheet == nil, !recording {
            hints?.update(event.modifierFlags)
            choices?.commandDown = event.modifierFlags.contains(.command)
        }
        if event.type == .keyDown, isKeyWindow, choices?.handle(event) == true { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        choices?.dismiss()
        hints?.reset()
        super.resignKey()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow, isVisible, NSApp.keyWindow === self, attachedSheet == nil,
              event.window === self, !recording,
              !((firstResponder as? NSTextView)?.isEditable ?? false) else {
            return super.performKeyEquivalent(with: event)
        }
        if let choices, choices.menu != nil {
            return choices.handle(event) || super.performKeyEquivalent(with: event)
        }
        guard let key = SettingsKey(event: event), let target = target(for: key), let action = target.action else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat {
            let padding = max(0, (SettingsLayout.rowHeight - target.bounds.height) / 2)
            target.scrollToVisible(target.bounds.insetBy(dx: 0, dy: -padding))
            action()
        }
        return true
    }

    func target(for key: SettingsKey) -> SettingsKeyTarget? {
        let matches = targets.allObjects.filter {
            $0.key == key && $0.window === self && !$0.isHiddenOrHasHiddenAncestor
        }
        return matches.count == 1 ? matches.first : nil
    }
}

/// 跟随控件进出窗口，切换页面、隐藏操作后不留下快捷键。
class SettingsKeyTarget: NSView {
    var key: SettingsKey?
    var action: (() -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        (window as? SettingsWindow)?.targets.remove(self)
        super.viewWillMove(toWindow: newWindow)
        (newWindow as? SettingsWindow)?.targets.add(self)
    }
}

private struct SettingsKeyAnchor: NSViewRepresentable {
    let key: SettingsKey
    let action: () -> Void

    func makeNSView(context: Context) -> SettingsKeyTarget { SettingsKeyTarget() }

    func updateNSView(_ view: SettingsKeyTarget, context: Context) {
        view.key = context.environment.isEnabled ? key : nil
        view.action = action
    }
}

extension EnvironmentValues {
    @Entry var showSettingsKeys = false
}

enum SettingsKeyPosition {
    case tab, button, toggle, beforeControl, afterControl

    var alignment: Alignment {
        switch self {
        case .beforeControl: .leading
        case .afterControl, .toggle: .trailing
        default: .topTrailing
        }
    }

    @ViewBuilder func badge(for key: SettingsKey) -> some View {
        let badge = SettingsShortcutBadge(label: key.label)
        switch self {
        case .tab: badge.offset(x: -5, y: 4)
        case .button: badge.offset(x: 3, y: -10)
        case .toggle: badge.offset(x: -56)
        // 以控件边缘为锚点向外排版，组合键变宽也不会压住控件。
        case .beforeControl: badge.padding(.trailing, 10).frame(width: 0, alignment: .trailing)
        case .afterControl: badge.padding(.leading, 10).frame(width: 0, alignment: .leading)
        }
    }
}

extension View {
    func settingsKey(_ key: SettingsKey, position: SettingsKeyPosition = .button,
                     action: @escaping () -> Void) -> some View {
        background {
            SettingsKeyAnchor(key: key, action: action)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .modifier(SettingsKeyHint(key: key, position: position))
    }
}

struct SettingsButton<Label: View>: View {
    var key: SettingsKey?
    var position: SettingsKeyPosition = .button
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        let button = Button(action: action, label: label)
        if let key {
            button.settingsKey(key, position: position, action: action)
        } else {
            button
        }
    }
}

struct SettingsKeyHint: ViewModifier {
    let key: SettingsKey
    let position: SettingsKeyPosition
    @Environment(\.showSettingsKeys) private var showAll
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func body(content: Content) -> some View {
        let show = enabled && (showAll || (hovering && activeState == .key))
        content
            .onHover { hovering = $0 }
            .overlay(alignment: position.alignment) {
                if show {
                    position.badge(for: key)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: show)
    }
}

struct SettingsShortcutBadge: View {
    let label: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var body: some View {
        let key = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let dark = scheme == .dark
        Text(verbatim: label)
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 3)
            .frame(minWidth: 19, minHeight: 12.5)
            .fixedSize()
            .background {
                key.fill(Color(white: dark ? 0.075 : 0.72)).offset(y: 1)
                key.fill(LinearGradient(colors: [Color(white: dark ? 0.32 : 1),
                                                 Color(white: dark ? 0.235 : 0.93)],
                                        startPoint: .top, endPoint: .bottom))
                key.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.6 : 0.18),
                                 lineWidth: 1 / scale)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(dark ? 0.22 : 0.1), radius: 1, y: 1)
    }
}
