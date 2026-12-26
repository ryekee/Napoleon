import Combine
import SwiftUI
import Sparkle

enum UpdateCheckStatus: Equatable {
    case idle
    case checking
    case available(String)
    case upToDate
    case failed(String)
}

enum UpdateMode: CaseIterable {
    case manual, notify, install
}

/// Owns Sparkle for the app's lifetime, including when Settings is closed.
@MainActor
final class UpdateChecker: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    // Both the custom and standard offers can be brought forward from the menu bar.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    @Published private(set) var mode: UpdateMode = .manual
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var status: UpdateCheckStatus = .idle

    var currentVersion: String { driver.currentVersion }
    var currentBuild: String { driver.currentBuild }

    private let bundle: Bundle
    private lazy var driver = SettingsUpdateDriver(hostBundle: bundle, delegate: self)
    private lazy var updater = SPUUpdater(hostBundle: bundle, applicationBundle: .main, userDriver: driver, delegate: nil)

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init()
        driver.onStatusChange = { [weak self] in self?.status = $0 }
        // Sparkle persists both preferences and can change them from its own dialogs.
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .combineLatest(updater.publisher(for: \.automaticallyDownloadsUpdates))
            .map { checks, downloads in checks ? (downloads ? .install : .notify) : .manual }
            .removeDuplicates()
            .assign(to: &$mode)
    }

    func setMode(_ mode: UpdateMode) {
        if mode == .manual {
            updater.automaticallyChecksForUpdates = false
        } else {
            if !updater.automaticallyChecksForUpdates { updater.automaticallyChecksForUpdates = true }
            updater.automaticallyDownloadsUpdates = mode == .install
        }
    }

    func start() {
        do {
            try updater.start()
            updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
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

/// Keep manual checks inline. Sparkle owns download, verification, installation and relaunch.
@MainActor
final class SettingsUpdateDriver: SPUStandardUserDriver, NSWindowDelegate {
    let currentVersion: String
    let currentBuild: String
    private var panel: NSPanel?
    private var pending: ((SPUUserUpdateChoice) -> Void)?
    var onStatusChange: ((UpdateCheckStatus) -> Void)?
    private var cancellation: (() -> Void)?

    override init(hostBundle bundle: Bundle, delegate: (any SPUStandardUserDriverDelegate)?) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        super.init(hostBundle: bundle, delegate: delegate)
    }

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        self.cancellation = cancellation
        onStatusChange?(.checking)
    }

    func cancelCheck() {
        cancellation?()
    }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = appcastItem.displayVersionString
        pending = reply
        finishCheck(.available(version))
        let respond: (SPUUserUpdateChoice) -> Void = { [weak self] in self?.resolveOffer($0) }
        // Preserve Sparkle's policy-specific actions and its handling of rich or remote notes.
        guard appcastItem.signingValidationStatus == .succeeded,
              !appcastItem.isCriticalUpdate, !appcastItem.isInformationOnlyUpdate, !appcastItem.isMajorUpgrade,
              state.stage != .installing, appcastItem.releaseNotesURL == nil,
              appcastItem.itemDescription == nil || appcastItem.itemDescriptionFormat == "plain-text" else {
            super.showUpdateFound(with: appcastItem, state: state, reply: respond)
            return
        }

        let sameVersion = currentVersion == version
        let content = NSHostingView(rootView: UpdateOffer(
            installed: sameVersion ? "\(currentVersion) (\(currentBuild))" : currentVersion,
            available: sameVersion ? "\(version) (\(appcastItem.versionString))" : version,
            notes: appcastItem.itemDescription ?? "", choose: respond
        ))
        content.safeAreaRegions = []
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.identifier = .init("update.offer")
        window.title = String(localized: "Napoleon update available")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = content
        window.center()
        panel = window
        if state.userInitiated { showUpdateInFocus() } else { window.orderBack(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        resolveOffer(.dismiss)
    }

    override func showUpdateInFocus() {
        guard let panel else { super.showUpdateInFocus(); return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    // Sparkle may end the session itself. Only a user action should invoke the reply.
    private func resolveOffer(_ choice: SPUUserUpdateChoice? = nil) {
        guard let reply = pending else { return }
        pending = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        onStatusChange?(.idle)
        if let choice { reply(choice) }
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
        resolveOffer()
        super.dismissUpdateInstallation()
    }

    private func finishCheck(_ status: UpdateCheckStatus) {
        cancellation = nil
        onStatusChange?(status)
    }
}
