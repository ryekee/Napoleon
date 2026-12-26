import SwiftUI

/// 切换器与设置预览共用。渐变只在鼠标所在的一边出现，不分割静止卡片。
struct EdgeTilingCue: View {
    let side: TileSide
    let isDark: Bool

    var body: some View {
        let left = side == .left
        GeometryReader { proxy in
            let width = proxy.size.width
            let size = min(32, width * 0.19)
            let gold = Color(red: 1, green: 0.72, blue: 0.21)
            LinearGradient(stops: [
                .init(color: gold.opacity(isDark ? 0.67 : 0.56), location: 0),
                .init(color: gold.opacity(0.26), location: 0.21),
                .init(color: gold.opacity(0), location: 0.36)
            ], startPoint: left ? .leading : .trailing, endPoint: left ? .trailing : .leading)
            .clipShape(.rect(cornerRadius: min(16, width * 0.14)))

            let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            Image(systemName: left ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled")
                .font(.system(size: size * 0.54, weight: .semibold))
                .foregroundStyle(SettingsPalette.goldInk)
                .frame(width: size, height: size * 0.91)
                .background {
                    shape.fill(SettingsPalette.goldEdge).offset(y: SettingsKeycap.depth)
                    shape.fill(LinearGradient(colors: [Color(red: 1, green: 0.87, blue: 0.55), gold],
                                              startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(.white.opacity(0.52), lineWidth: 0.7)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(isDark ? 0.33 : 0.18), radius: 3, y: 2)
                .position(x: width * (left ? 0.125 : 0.875), y: proxy.size.height * 0.44)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
