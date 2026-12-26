import AppKit
import Darwin
import SwiftUI

struct DiagnosticEmailDraft {
    let systemModel: String
    let macOSVersion: String
    let appVersion: String
    let appBuild: String

    func url(bundle: Bundle = .main) -> URL? {
        let template = String(
            localized: "System model: %@\nmacOS version: %@\nNapoleon version: %@ (build %@)\n\nPlease attach the diagnostic ZIP opened in Finder. Napoleon does not upload it automatically.",
            bundle: bundle
        )
        let body = String(format: template, systemModel, macOSVersion, appVersion, appBuild)
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "hi@ryek.ee"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Napoleon diagnostics"),
            URLQueryItem(name: "body", value: body)
        ]
        return components.url
    }
}

private enum SystemInformation {
    static var hardwareModelIdentifier: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else {
            return "Unknown"
        }

        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &value, &size, nil, 0) == 0 else {
            return "Unknown"
        }
        return String(cString: value)
    }

    static var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let base = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion == 0 ? base : "\(base).\(version.patchVersion)"
    }
}

/// About 页诊断入口的持久展示状态。
///
/// 本对象由 `AppServices` 持有，不随 `SettingsView` 切页销毁：这样生成期间即使
/// AboutView 被重建，新视图仍会看到同一把单飞锁，不能启动第二份报告。
@MainActor
final class AboutDiagnosticsPresentation: ObservableObject {
    enum Completion {
        case handedOff
        case failed(String)
    }

    @Published private(set) var selectedIssue: DiagnosticIssue = .default
    @Published private(set) var isPreparing = false
    @Published private(set) var error: String?

    var isRecordingSearchDetails: Bool {
        selectedIssue == .search
    }

    @discardableResult
    func selectIssue(_ issue: DiagnosticIssue) -> Bool {
        guard !isPreparing else { return false }
        selectedIssue = issue
        error = nil
        return true
    }

    /// MainActor 上同步完成 check-and-set，因此重建后的视图也无法穿透生成锁。
    func beginPreparation() -> Bool {
        guard !isPreparing else { return false }
        isPreparing = true
        error = nil
        return true
    }

    func finishPreparation(_ completion: Completion) {
        guard isPreparing else { return }
        defer { isPreparing = false }

        switch completion {
        case .handedOff:
            selectedIssue = .general
            error = nil
        case .failed(let message):
            error = message
        }
    }

    static func privacyDisclosure(for issue: DiagnosticIssue, bundle: Bundle = .main) -> String {
        switch issue {
        case .general:
            String(
                localized: "Includes app names, Bundle IDs, window counts and IDs, permission states, hotkey events, durations, and error codes. Excludes window titles, searches, file paths, and images.",
                bundle: bundle
            )
        case .search:
            String(
                localized: "Adds raw search text and matching window titles. Napoleon does not separately read file paths or images, but the text itself may contain file names or paths.",
                bundle: bundle
            )
        case .thumbnail:
            String(
                localized: "Adds cached window images. Napoleon does not separately add search text, window titles, or file paths, but they may appear in the images. No new screenshots are taken.",
                bundle: bundle
            )
        }
    }

    /// ZIP 先在 Finder 中定位，再用 mailto 打开用户的默认邮件客户端。
    /// 邮件不自动附加 ZIP，也不代表用户最终点击了 Send。
    func handOffPreparedReport(
        _ attachment: URL,
        mailtoURL: URL?,
        revealInFinder: @MainActor (URL) -> Void,
        openEmail: @MainActor (URL) -> Bool,
        markHandedOff: @MainActor () -> Void
    ) {
        guard isPreparing else { return }
        revealInFinder(attachment)

        guard let mailtoURL, openEmail(mailtoURL) else {
            finishPreparation(
                .failed(
                    String(
                        localized: "Could not open your default email app. The ZIP is selected in Finder; attach it manually to an email to hi@ryek.ee."
                    )
                )
            )
            return
        }

        markHandedOff()
        finishPreparation(.handedOff)
    }
}

extension UpdateMode {
    var menuTitle: String {
        switch self {
        case .manual: String(localized: "Off")
        case .notify: String(localized: "Notify Only")
        case .install: String(localized: "Install on Quit")
        }
    }

    var help: String {
        switch self {
        case .manual: String(localized: "Check for updates manually")
        case .notify: String(localized: "Check daily and notify me")
        case .install: String(localized: "Download and install on quit")
        }
    }
}

extension DiagnosticIssue {
    var menuTitle: String {
        switch self {
        case .general: String(localized: "General")
        case .search: String(localized: "Search")
        case .thumbnail: String(localized: "Thumbnails")
        }
    }
}

/// 设置窗口的「关于」页包含版本、应用内更新和诊断入口。
struct AboutView: View {
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var diagnostics: DiagnosticsService
    @ObservedObject var presentation: AboutDiagnosticsPresentation

    var body: some View {
        SettingsCard {
            HStack {
                SettingsBrand { Text(verbatim: "Every window has its Waterloo.") }
                Spacer()
                Text(verbatim: "\(updateChecker.currentVersion) (\(updateChecker.currentBuild))")
                    .monospacedDigit()
                    .foregroundStyle(SettingsPalette.secondary)
                    .textSelection(.enabled)
                    .accessibilityLabel(Text("Version \(updateChecker.currentVersion) (build \(updateChecker.currentBuild))"))
            }
        }
        updateSection
        diagnosticsSection
    }

    private var updateSection: some View {
        let checking = updateChecker.status == .checking
        return SettingsCard {
            HStack(spacing: 12) {
                updateStatusLabel
                Spacer()
                SettingsActionButton(width: SettingsKeycap.menuWidth,
                                     action: checking ? updateChecker.cancelCheck : updateChecker.check) {
                    if checking {
                        Text("Cancel")
                    } else if case .available = updateChecker.status {
                        Text("View Update")
                    } else {
                        Text("Check for Updates")
                    }
                }
                .accessibilityIdentifier(checking ? "about.cancelUpdateCheck" : "about.checkForUpdates")
                .disabled(!checking && !updateChecker.canCheckForUpdates)
            }
            SettingsDivider()
            HStack {
                Text("Automatic updates")
                Spacer()
                SettingsMenu(title: "Automatic updates",
                             selection: Binding(get: { updateChecker.mode }, set: updateChecker.setMode),
                             options: UpdateMode.allCases, name: \.menuTitle)
                .help(updateChecker.mode.help)
                .accessibilityHint(Text(verbatim: updateChecker.mode.help))
                .accessibilityIdentifier("about.updateMode")
            }
        }
    }

    @ViewBuilder
    private var updateStatusLabel: some View {
        switch updateChecker.status {
        case .idle:
            SettingsLabel("Software Update", icon: .download)
        case .checking:
            HStack {
                ProgressView().controlSize(.small)
                Text("Checking…")
            }
        case .available(let version):
            SettingsLabel("Napoleon \(version) available", icon: .download)
        case .upToDate:
            Label("You are up to date", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).labelStyle(.titleAndIcon)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(SettingsPalette.accent)
        }
    }

    private var diagnosticsSection: some View {
        SettingsCard {
            HStack {
                SettingsLabel("Diagnostics", icon: .activity)
                Spacer()
                SettingsActionButton(width: SettingsKeycap.menuWidth, action: prepareDiagnosticsEmail) {
                    HStack(spacing: 6) {
                        if presentation.isPreparing {
                            ProgressView().controlSize(.small)
                            Text("Preparing…")
                        } else {
                            Text("Share data...")
                        }
                    }
                }
                .accessibilityIdentifier("about.prepareEmail")
                .disabled(presentation.isPreparing)
            }
            SettingsDivider()
            HStack {
                Text("Issue type")
                Spacer()
                SettingsMenu(title: "Issue type", selection: Binding(
                    get: { presentation.selectedIssue },
                    set: { newIssue in
                        guard presentation.selectIssue(newIssue) else { return }
                        diagnostics.selectIssue(newIssue)
                    }
                ), options: DiagnosticIssue.allCases, name: \.menuTitle)
                .accessibilityIdentifier("about.issuePicker")
                .disabled(presentation.isPreparing)
            }
            SettingsDivider()
            HStack(alignment: .top, spacing: 10) {
                SettingsIcon.shield.image()
                Text(verbatim: issuePrivacyDescription)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsPalette.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.isRecordingSearchDetails {
                Label("Recording search details", systemImage: "record.circle.fill")
                    .font(.callout).foregroundStyle(SettingsPalette.accent).padding(.top, 10)
            }
            if let error = presentation.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }
        }
    }

    private var issuePrivacyDescription: String {
        AboutDiagnosticsPresentation.privacyDisclosure(for: presentation.selectedIssue)
    }

    private func prepareDiagnosticsEmail() {
        let diagnostics = diagnostics
        let presentation = presentation
        let mailtoURL = DiagnosticEmailDraft(
            systemModel: SystemInformation.hardwareModelIdentifier,
            macOSVersion: SystemInformation.macOSVersion,
            appVersion: updateChecker.currentVersion,
            appBuild: updateChecker.currentBuild
        ).url()
        guard presentation.beginPreparation() else { return }

        Task { @MainActor [diagnostics, presentation] in
            do {
                let attachment = try await diagnostics.prepareReport()
                presentation.handOffPreparedReport(
                    attachment,
                    mailtoURL: mailtoURL,
                    revealInFinder: {
                        NSWorkspace.shared.activateFileViewerSelecting([$0])
                    },
                    openEmail: { NSWorkspace.shared.open($0) },
                    markHandedOff: { diagnostics.reportWasHandedOff() }
                )
            } catch {
                presentation.finishPreparation(
                    .failed(
                        String(
                            format: String(localized: "Could not prepare diagnostics: %@"),
                            error.localizedDescription
                        )
                    )
                )
            }
        }
    }
}
