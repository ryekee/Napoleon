import AppKit
import NapoleonCore
import SwiftUI

/// 只使用示例窗口。分组和配色与实际切换器相同，文字保留可读字号。
struct SwitcherPreview: View {
    @ObservedObject var settings: SettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let windows = [
        WindowInfo(id: 1, pid: 0, appName: String(localized: "Finder"),
                   appBundleID: "com.apple.finder", title: String(localized: "Downloads")),
        WindowInfo(id: 2, pid: 0, appName: "Safari",
                   appBundleID: "com.apple.Safari", title: String(localized: "Travel Guide")),
        WindowInfo(id: 3, pid: 0, appName: String(localized: "Notes"),
                   appBundleID: "com.apple.Notes", title: String(localized: "Shopping List")),
        WindowInfo(id: 4, pid: 0, appName: "Safari",
                   appBundleID: "com.apple.Safari", title: "Napoleon")
    ]

    private static let icons: [String: NSImage] = {
        var icons = [String: NSImage]()
        for id in Set(windows.compactMap(\.appBundleID)) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                icons[id] = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        return icons
    }()

    var body: some View {
        let style = SwitcherStyle(cardSize: settings.cardSize, showsWindowTitle: settings.showWindowTitle,
                                  isDark: !settings.followSystemAppearance || scheme == .dark)
        let items = SwitcherItem.make(from: Self.windows, groupByApplication: settings.groupWindowsByApplication)
        HStack(spacing: 6) {
            ForEach(items, id: \.id) { item in
                card(item, style: style)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: style)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: items.count)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .frame(minHeight: 134)
        .background(
            LinearGradient(colors: style.panelColors.map { Color(cgColor: $0) },
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: .rect(cornerRadius: 16)
        )
        .accessibilityHidden(true)
        .allowsHitTesting(settings.edgeTilingEnabled)
    }

    private func card(_ item: SwitcherItem, style: SwitcherStyle) -> some View {
        let width = 12 + style.thumbnailSize.width * 0.39
        let caption = style.caption(title: item.primary.title, appName: item.primary.appName)
        let area = CGRect(x: 0, y: 0, width: width, height: width * 0.62)
        let fan = ThumbnailFan(image: area.size, in: area, count: item.windows.count)
        return VStack(spacing: 1) {
            ZStack {
                ForEach(fan.cards.indices.reversed(), id: \.self) { index in
                    let card = fan.cards[index]
                    thumbnail(item.windows[index].id)
                        .frame(width: 100, height: 62)
                        .clipShape(.rect(cornerRadius: 7))
                        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                        .scaleEffect(fan.size.width / 100)
                        .rotationEffect(.radians(-card.angle))
                        .frame(width: area.width, height: area.height)
                        .offset(x: card.center.x - area.midX, y: area.midY - card.center.y)
                }
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: -7) {
                    ForEach(item.windows) { window in
                        if let icon = Self.icons[window.appBundleID ?? ""] {
                            Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                        }
                    }
                }
                .offset(y: 6)
            }
            .padding(.bottom, 6)
            Text(verbatim: caption.primary)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(cgColor: style.primaryTextColor))
            if let secondary = caption.secondary {
                Text(verbatim: secondary)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(cgColor: style.secondaryTextColor))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .frame(width: width)
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color(cgColor: style.cardFill(selected: item.id == 2)),
                    in: .rect(cornerRadius: 13))
        .overlay {
            if settings.edgeTilingEnabled { EdgeTilingPreview(isDark: style.isDark) }
        }
    }

    @ViewBuilder private func thumbnail(_ id: WindowID) -> some View {
        switch id {
        case 1:
            HStack(spacing: 8) {
                Color(white: 0.87).frame(width: 23)
                Grid(horizontalSpacing: 12, verticalSpacing: 5) {
                    ForEach(0..<2) { _ in
                        GridRow { ForEach(0..<2) { _ in Image(systemName: "folder.fill") } }
                    }
                }
                .font(.system(size: 18)).foregroundStyle(.cyan.gradient)
                Spacer(minLength: 0)
            }
            .background(.white)
        case 2:
            Image(systemName: "mountain.2.fill")
                .font(.system(size: 43))
                .foregroundStyle(.white, Color(red: 0.18, green: 0.38, blue: 0.5))
                .offset(y: 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [.cyan, .orange.opacity(0.8)], startPoint: .top, endPoint: .bottom))
        case 3:
            VStack(alignment: .leading, spacing: 6) {
                Color.yellow.frame(height: 11)
                ForEach([60, 42, 51], id: \.self) { length in
                    Capsule().fill(Color(white: 0.78)).frame(width: CGFloat(length), height: 3).padding(.leading, 12)
                }
                Spacer(minLength: 0)
            }
            .background(.white)
        default:
            Image("UpdateViewer").resizable().scaledToFill()
        }
    }
}

/// 示例卡片仅演示悬停效果，不移动任何真实窗口。
private struct EdgeTilingPreview: View {
    let isDark: Bool
    @State private var side: TileSide?

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(.rect)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        side = TileSide.hit(x: point.x, in: CGRect(origin: .zero, size: proxy.size))
                    case .ended:
                        side = nil
                    }
                }
                .overlay {
                    if let side { EdgeTilingCue(side: side, isDark: isDark) }
                }
        }
    }
}
