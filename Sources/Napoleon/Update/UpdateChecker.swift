import Combine
import Foundation
import Sparkle

enum UpdateCheckStatus: Equatable {
    case idle
    case checking
    case upToDate
    case failed(String)
}

/// Owns Sparkle for the app's lifetime, including when Settings is closed.
@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var status: UpdateCheckStatus = .idle

    let currentVersion: String
    let currentBuild: String

    private let updater: SPUUpdater
    private let driver: SettingsUpdateDriver
    private var availabilityObservation: AnyCancellable?

    init(bundle: Bundle = .main) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

        driver = SettingsUpdateDriver(hostBundle: bundle, delegate: nil)
        updater = SPUUpdater(hostBundle: bundle, applicationBundle: .main, userDriver: driver, delegate: nil)
        driver.onStatusChange = { [weak self] in self?.status = $0 }
    }

    func start() {
        do {
            try updater.start()
            availabilityObservation = updater.publisher(for: \.canCheckForUpdates)
                .sink { [weak self] available in self?.canCheckForUpdates = available }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func check() {
        guard updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    func cancelCheck() {
        driver.cancelCheck()
    }
}

/// Report check progress and results in Settings. Sparkle presents the installation
/// confirmation and manages the rest of the update once a new version is found.
@MainActor
final class SettingsUpdateDriver: SPUStandardUserDriver {
    var onStatusChange: ((UpdateCheckStatus) -> Void)?
    private var cancellation: (() -> Void)?

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        onStatusChange?(.checking)
    }

    func cancelCheck() {
        cancellation?()
    }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        finishCheck(.idle)
        super.showUpdateFound(with: appcastItem, state: state, reply: reply)
    }

    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let issue = error as NSError
        let reason = issue.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
        switch reason?.int32Value {
        case SPUNoUpdateFoundReason.onLatestVersion.rawValue, SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue:
            finishCheck(.upToDate)
        default:
            finishCheck(.failed(issue.localizedRecoverySuggestion ?? issue.localizedDescription))
        }
        acknowledgement()
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard cancellation != nil else {
            super.showUpdaterError(error, acknowledgement: acknowledgement)
            return
        }
        let issue = error as NSError
        finishCheck(.failed(issue.localizedRecoverySuggestion ?? issue.localizedDescription))
        acknowledgement()
    }

    override func dismissUpdateInstallation() {
        if cancellation != nil { finishCheck(.idle) }
        super.dismissUpdateInstallation()
    }

    private func finishCheck(_ status: UpdateCheckStatus) {
        cancellation = nil
        onStatusChange?(status)
    }
}
