import AppKit
import CryptoKit
import Network
import Sparkle
import SwiftUI
import Testing
@testable import Napoleon

@MainActor
@Suite struct UpdateCheckerTests {
    @Test func offerKeepsReturnAndEscapeActions() async throws {
        let keys: [(String, UInt16, SPUUserUpdateChoice)] = [("\r", 36, .install), ("\u{1b}", 53, .dismiss)]
        for (characters, code, expected) in keys {
            var choices: [SPUUserUpdateChoice] = []
            let host = NSHostingView(rootView: UpdateOffer(installed: "1.0", available: "1.1", notes: "") {
                choices.append($0)
            })
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            defer { panel.close() }
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ))
            panel.sendEvent(event)
            for _ in 0..<50 where choices.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(choices == [expected])
        }
    }

    @Test func applicationHasSignedDailyUpdatesConfigured() throws {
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
        #expect(app.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == true)
        #expect(app.object(forInfoDictionaryKey: "SUScheduledCheckInterval") as? Int == 86_400)
        #expect(app.object(forInfoDictionaryKey: "SUAutomaticallyUpdate") as? Bool == false)
        #expect(app.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") == nil)
        #expect(NSImage(named: "UpdateViewer")?.size == NSSize(width: 464, height: 192))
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

/// Use Sparkle itself with an isolated preferences domain. Only loopback traffic, no production key or installer.
@MainActor
@Suite struct ScheduledUpdateTests {
    private let key = Curve25519.Signing.PrivateKey()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var identifier: String { "com.napoleon.test.\(directory.lastPathComponent)" }

    private func makeHost(port: UInt16 = 0) throws -> Bundle {
        let contents = directory.appendingPathComponent("Test.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let feed = "http://127.0.0.1:\(port)/appcast.xml"
        var info = try #require(Bundle.main.infoDictionary)
        info["CFBundleIdentifier"] = identifier
        info["CFBundleVersion"] = "1"
        info["CFBundleShortVersionString"] = "1.0"
        info["SUFeedURL"] = feed
        info["SUPublicEDKey"] = key.publicKey.rawRepresentation.base64EncodedString()
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return try #require(Bundle(url: contents.deletingLastPathComponent()))
    }

    private func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: identifier)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func modesPersistWithoutOverridingUserChoiceAtLaunch() throws {
        defer { cleanUp() }
        let host = try makeHost()
        let checker = UpdateChecker(bundle: host)
        #expect(checker.mode == .notify)
        for mode: UpdateMode in [.install, .manual, .notify, .manual, .install] {
            checker.setMode(mode)
            #expect(checker.mode == mode)
            #expect(UpdateChecker(bundle: host).mode == mode)
        }
    }

    @Test func scheduledCheckPresentsAnUnfocusedOfferAndClosingItEndsTheSession() async throws {
        defer { cleanUp() }
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
        <channel><title>Test</title><item>
        <sparkle:version>2</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
        <description sparkle:format="plain-text">• Example</description>
        <enclosure url="https://example.invalid/test.dmg" length="123" type="application/octet-stream"/>
        </item></channel></rss>
        """
        let data = Data(xml.utf8)
        let signature = try key.signature(for: data).base64EncodedString()
        let body = xml + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(data.count)\n-->"
        let response = Data("HTTP/1.1 200 OK\r\nContent-Type: application/xml\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let port = try #require(listener.port)
        let checker = UpdateChecker(bundle: try makeHost(port: port.rawValue))
        checker.start()
        for _ in 0..<100 where checker.status == .idle {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(checker.status == .available("2.0"))
        let offer = try #require(NSApp.windows.first { $0.identifier?.rawValue == "update.offer" })
        #expect(offer.isVisible)
        #expect(!offer.isKeyWindow)
        #expect(checker.canCheckForUpdates)
        offer.performClose(nil)
        #expect(checker.status == .idle)
    }
}
