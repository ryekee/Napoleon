import SwiftUI

/// 菜单栏和「关于」共享同一次检查，包括取消和唤起已发现的更新。
struct UpdateCheckButton: View {
    @ObservedObject var checker: UpdateChecker
    let identifierPrefix: String
    var key: SettingsKey? = nil
    var beforeShowingOffer: () -> Void = {}

    var body: some View {
        let checking = checker.status == .checking
        SettingsButton(key: key) {
            if checking {
                checker.cancelCheck()
            } else {
                if case .available = checker.status { beforeShowingOffer() }
                checker.check()
            }
        } label: {
            // 在同一个 Text 上更换标题，避免 SwiftUI 切换视图分支时把焦点移到下一个按钮。
            Text(title).frame(width: SettingsKeycap.menuWidth)
        }
        .keycapButton(emphasis)
        .accessibilityIdentifier(identifierPrefix + (checking ? ".cancelUpdateCheck" : ".checkForUpdates"))
        .disabled(!checking && !checker.canCheckForUpdates)
    }

    private var title: LocalizedStringKey {
        switch checker.status {
        case .checking: "Cancel"
        case .available: "View Update"
        default: "Check for Updates"
        }
    }

    private var emphasis: SettingsKeycap.Emphasis {
        if case .available = checker.status { return .prominent }
        return .standard
    }
}
