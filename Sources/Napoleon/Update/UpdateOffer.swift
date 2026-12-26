import Sparkle
import SwiftUI

struct UpdateOffer: View {
    let installed: String
    let available: String
    let notes: String
    let choose: (SPUUserUpdateChoice) -> Void

    @FocusState private var laterFocused: Bool
    @State private var hasBeenKey = false
    @Environment(\.controlActiveState) private var activeState

    private var lines: [String] {
        notes.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            Image("UpdateViewer")
                .resizable()
                .frame(width: 464, height: 192)
                .accessibilityHidden(true)

            VStack(spacing: 7) {
                Text("Napoleon update available")
                    .font(.title2.bold())
                HStack(spacing: 10) {
                    Text(verbatim: installed).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(verbatim: available).fontWeight(.semibold)
                }
                .font(.system(.body, design: .monospaced))
                .accessibilityElement(children: .combine)
            }
            .padding(.vertical, 18)

            if !lines.isEmpty {
                Divider()
                ViewThatFits(in: .vertical) {
                    changes.fixedSize(horizontal: false, vertical: true)
                    ScrollView { changes }
                }
                .frame(maxHeight: 212)
            }

            Divider()
            HStack(spacing: 8) {
                Button("Skip This Version") { choose(.skip) }
                    .keycapButton()
                    .fixedSize()
                    .accessibilityIdentifier("update.skip")
                Spacer(minLength: 0)
                Button("Later") { choose(.dismiss) }
                    .keyboardShortcut(.cancelAction)
                    .keycapButton(focus: $laterFocused)
                    .accessibilityIdentifier("update.later")
                Button("Update Now") { choose(.install) }
                    .keyboardShortcut(.defaultAction)
                    .keycapButton(.prominent)
                    .accessibilityIdentifier("update.install")
            }
            .controlSize(.large)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(SettingsPalette.canvas)
        }
        // Scheduled offers are initially ordered behind the active app. AppKit chooses the
        // first button when the panel becomes key, after SwiftUI has applied its default focus.
        .task(id: activeState) {
            guard activeState == .key, !hasBeenKey else { return }
            hasBeenKey = true
            laterFocused = true
        }
        .background(SettingsPalette.surface)
        .fontDesign(.rounded)
        .tint(SettingsPalette.tint)
        .focusEffectDisabled()
        .frame(width: 464)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What’s New").font(.headline)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if line.hasPrefix("• ") {
                        Text(verbatim: "•").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(verbatim: String(line.dropFirst(2)))
                    } else {
                        Text(verbatim: line)
                    }
                }
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .textSelection(.enabled)
    }
}
