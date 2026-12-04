import Combine
import Foundation
import Sparkle

/// Owns Sparkle for the app's lifetime, including when Settings is closed.
@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    let currentVersion: String
    let currentBuild: String

    private let controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    )
    private var availabilityObservation: AnyCancellable?

    init(bundle: Bundle = .main) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    func start() {
        controller.startUpdater()
        availabilityObservation = controller.updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] available in self?.canCheckForUpdates = available }
    }

    func check() {
        guard controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }
}
