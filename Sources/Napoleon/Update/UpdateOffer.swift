import Sparkle
import SwiftUI

struct UpdateOffer: View {
    let installed: String
    let available: String
    let notes: String
    let choose: (SPUUserUpdateChoice) -> Void

    private enum Action { case later, install }
    @FocusState private var focus: Action?
    @State private var hoveringLater = false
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
            HStack(spacing: 10) {
                Button { choose(.skip) } label: {
                    Text("Skip This Version").padding(.horizontal, 6).frame(height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .quietHighlight(radius: 16)
                .accessibilityIdentifier("update.skip")
                Spacer()
                Button { choose(.dismiss) } label: {
                    Text("Later")
                        .padding(.horizontal, 16).frame(height: 28)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .background(SettingsPalette.tint.opacity(focus == .later ? 0.13 : hoveringLater ? 0.075 : 0),
                                    in: Capsule())
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain)
                .focused($focus, equals: .later)
                .onHover { hoveringLater = $0 }
                .accessibilityIdentifier("update.later")
                Button("Update Now") { choose(.install) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .focused($focus, equals: .install)
                    .brightness(focus == .install ? -0.1 : 0)
                    .accessibilityIdentifier("update.install")
            }
            .controlSize(.large)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        // Scheduled offers are initially ordered behind the active app. AppKit chooses the
        // first button when the panel becomes key, after SwiftUI has applied its default focus.
        .task(id: activeState) {
            guard activeState == .key, !hasBeenKey else { return }
            hasBeenKey = true
            focus = .later
        }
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
