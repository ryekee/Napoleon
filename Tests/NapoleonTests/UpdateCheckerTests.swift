import Foundation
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
}
