import Foundation
import Sparkle
import Testing
@testable import Napoleon

@MainActor
@Suite struct UpdateCheckerTests {
    @Test func applicationHasSignedManualUpdatesConfigured() throws {
        let app = Bundle.main
        let checker = UpdateChecker(bundle: app)
        #expect(checker.currentVersion == app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        #expect(Int(checker.currentBuild).map { $0 > 0 } == true)
        #expect(app.object(forInfoDictionaryKey: "SUFeedURL") as? String ==
                "https://github.com/ryekee/Napoleon/releases/latest/download/appcast.xml")
        let key = try #require(app.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
        #expect(app.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true)
        #expect(app.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true)
        #expect(app.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false)
        #expect(app.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool == false)
    }

    @Test func currentVersionIsReportedInlineAndSurvivesSparkleDismissal() {
        let driver = SettingsUpdateDriver(hostBundle: .main, delegate: nil)
        var statuses: [UpdateCheckStatus] = []
        driver.onStatusChange = { statuses.append($0) }
        driver.showUserInitiatedUpdateCheck(cancellation: {})

        var acknowledged = false
        let latest = NSError(domain: SUSparkleErrorDomain, code: 1001, // SUNoUpdateError
                             userInfo: [SPUNoUpdateFoundReasonKey: SPUNoUpdateFoundReason.onLatestVersion.rawValue])
        driver.showUpdateNotFoundWithError(latest) { acknowledged = true }
        driver.dismissUpdateInstallation()

        #expect(acknowledged)
        #expect(statuses == [.checking, .upToDate])
    }

    @Test func cancellationClearsProgressAndCheckErrorsStayInline() {
        let driver = SettingsUpdateDriver(hostBundle: .main, delegate: nil)
        var statuses: [UpdateCheckStatus] = []
        driver.onStatusChange = { statuses.append($0) }
        var cancellations = 0
        driver.showUserInitiatedUpdateCheck { cancellations += 1 }
        driver.cancelCheck()
        driver.dismissUpdateInstallation()
        driver.cancelCheck()
        #expect(cancellations == 1)
        #expect(statuses == [.checking, .idle])

        driver.showUserInitiatedUpdateCheck(cancellation: {})
        let issue = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                            userInfo: [NSLocalizedDescriptionKey: "Connection unavailable"])
        driver.showUpdaterError(issue, acknowledgement: {})
        driver.dismissUpdateInstallation()
        #expect(statuses == [.checking, .idle, .checking, .failed("Connection unavailable")])
    }
}
