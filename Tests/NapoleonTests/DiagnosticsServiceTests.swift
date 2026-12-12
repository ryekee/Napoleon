import CoreGraphics
import Dispatch
import Foundation
import NapoleonCore
import Testing
@testable import Napoleon

@Suite struct DiagnosticsServiceTests {
    @Test func generalIsTheDefaultAndIssueDataIsNotCumulative() {
        #expect(DiagnosticIssue.default == .general)
        #expect(DiagnosticIssue.general.includesSearch == false)
        #expect(DiagnosticIssue.general.includesThumbnails == false)
        #expect(DiagnosticIssue.search.includesSearch == true)
        #expect(DiagnosticIssue.search.includesThumbnails == false)
        #expect(DiagnosticIssue.thumbnail.includesSearch == false)
        #expect(DiagnosticIssue.thumbnail.includesThumbnails == true)
    }

    @Test func searchStoreKeepsOnlyTheLastTwoHours() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = SearchDiagnosticStore(
            directory: directory,
            now: { Date(timeIntervalSince1970: 7_201) }
        )
        store.begin()
        store.append(.fixture(timestamp: Date(timeIntervalSince1970: 0), query: "old"))
        store.append(.fixture(timestamp: Date(timeIntervalSince1970: 7_201), query: "new"))

        let events = try await store.events(since: Date(timeIntervalSince1970: 1))
        #expect(events.map(\.query) == ["new"])
    }

    @Test func recordingAndDiscardNeverCreateAnIntermediateDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = SearchDiagnosticStore(directory: directory, now: { .searchDiagnosticTestNow })
        let event = DiagnosticSearchEvent.fixture(timestamp: .searchDiagnosticTestNow, query: "private")
        store.append(event)
        #expect(try await store.events(since: .distantPast).isEmpty)
        store.begin()
        store.append(event)
        #expect(try await store.events(since: .distantPast) == [event])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        store.discard()
        store.append(event)
        #expect(try await store.events(since: .distantPast).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func recordingNeedsNoWritableLocationAndIsIsolatedBySession() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("untouched".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SearchDiagnosticStore(directory: file.appending(path: "invalid"))
        store.begin()
        store.append(.fixture(timestamp: .now, query: "first"))
        store.begin()
        store.append(.fixture(timestamp: .now, query: "second"))
        #expect(try await store.events(since: .distantPast).map(\.query) == ["second"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "untouched")
    }

    @Test func outOfOrderEventsRespectTheDeadlineAndKeepCaptureOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let now = Date.searchDiagnosticTestNow
        let store = SearchDiagnosticStore(directory: directory, now: { now })
        store.begin()
        for age in [0, 7_201, 7_199, 7_200, 1] {
            store.append(.fixture(timestamp: now.addingTimeInterval(-Double(age)), query: "\(age)"))
        }
        #expect(try await store.events(since: .distantPast).map(\.query) == ["0", "7199", "1"])
        #expect(try await store.events(since: now.addingTimeInterval(-1)).map(\.query) == ["0", "1"])
    }

    @Test func launchRetriesOneOrTwoTransientSearchFileRemovalFailures() async throws {
        for failureCount in [1, 2] {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fileURL = directory.appending(path: "search-diagnostics.jsonl")
            let symbolicLinkTarget: URL?
            if failureCount == 1 {
                try Data("private regular".utf8).write(to: fileURL)
                symbolicLinkTarget = nil
            } else {
                let target = directory.appending(path: "private-target")
                try Data("private target".utf8).write(to: target)
                try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)
                symbolicLinkTarget = target
            }
            let harness = SearchFileRemovalHarness(failuresBeforeSuccess: failureCount)
            let store = SearchDiagnosticStore(
                directory: directory,
                removeLegacyFile: { url in try harness.remove(url) },
                scheduleFileRemovalRetry: { delay, action in harness.schedule(delay, action: action) },
                logSearchFileRemovalFailure: { code in harness.log(code) }
            )

            store.clearOnLaunch()
            try await waitForSearchRemovalAttempts(failureCount + 1, in: harness)

            #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
            #expect(harness.scheduledDelays == Array([1.0, 5.0].prefix(failureCount)))
            #expect(harness.errorCodes.isEmpty)
            if let symbolicLinkTarget {
                #expect(try String(contentsOf: symbolicLinkTarget, encoding: .utf8) == "private target")
            }
        }
    }

    @MainActor @Test func diagnosticsStartupRetriesLegacyRemovalWithoutEventsCall() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let harness = SearchFileRemovalHarness(failuresBeforeSuccess: 1)
        let store = SearchDiagnosticStore(
            directory: directory,
            now: { .searchDiagnosticTestNow },
            removeLegacyFile: { url in try harness.remove(url) },
            scheduleFileRemovalRetry: { delay, action in harness.schedule(delay, action: action) },
            logSearchFileRemovalFailure: { code in harness.log(code) }
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: directory.appending(path: "search-diagnostics.jsonl"))
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { _, _ in }
            ),
            searchStore: store,
            now: { .searchDiagnosticTestNow }
        )

        service.selectIssue(.search)
        service.selectIssue(.general)
        try await waitForSearchRemovalAttempts(2, in: harness)

        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "search-diagnostics.jsonl").path) == false)
        #expect(harness.scheduledDelays == [1])
    }

    @Test func exhaustedSearchFileRemovalRetriesLogAndExposeTheFinalErrorOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appending(path: "search-diagnostics.jsonl")
        try Data("private".utf8).write(to: fileURL)
        let harness = SearchFileRemovalHarness(failuresBeforeSuccess: .max)
        let store = SearchDiagnosticStore(
            directory: directory,
            removeLegacyFile: { url in try harness.remove(url) },
            scheduleFileRemovalRetry: { delay, action in harness.schedule(delay, action: action) },
            logSearchFileRemovalFailure: { code in harness.log(code) }
        )

        store.clearOnLaunch()
        try await waitForSearchRemovalAttempts(4, in: harness)

        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(harness.scheduledDelays == [1, 5, 30])
        #expect(harness.errorCodes == ["search_diagnostics_delete_failed"])
        var observedFinalError = false
        do {
            _ = try await store.events(since: .distantPast)
        } catch SearchStoreTestError.injectedSearchFileRemovalFailure {
            observedFinalError = true
        }
        #expect(observedFinalError)
        #expect(try await store.events(since: .distantPast).isEmpty)
    }

    @Test func successfulDefaultSearchFileRemovalSchedulesNoRetry() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appending(path: "search-diagnostics.jsonl")
        try Data("private".utf8).write(to: fileURL)
        let harness = SearchFileRemovalHarness(failuresBeforeSuccess: 0)
        let store = SearchDiagnosticStore(
            directory: directory,
            scheduleFileRemovalRetry: { delay, action in harness.schedule(delay, action: action) },
            logSearchFileRemovalFailure: { code in harness.log(code) }
        )

        store.clearOnLaunch()
        _ = try await store.events(since: .distantPast)

        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
        #expect(harness.scheduledDelays.isEmpty)
        #expect(harness.errorCodes.isEmpty)
    }

    @Test func retryDoesNotDeleteAReplacementAtTheSensitiveFilePath() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appending(path: "search-diagnostics.jsonl")
        try Data("original private".utf8).write(to: fileURL)
        let harness = SearchFileRemovalHarness(failuresBeforeSuccess: 1, defersRetries: true)
        let store = SearchDiagnosticStore(
            directory: directory,
            removeLegacyFile: { url in try harness.remove(url) },
            scheduleFileRemovalRetry: { delay, action in harness.schedule(delay, action: action) },
            logSearchFileRemovalFailure: { code in harness.log(code) }
        )

        store.clearOnLaunch()
        try await waitForSearchRemovalAttempts(1, in: harness)
        try FileManager.default.removeItem(at: fileURL)
        let replacementTarget = directory.appending(path: "replacement-target")
        try Data("replacement".utf8).write(to: replacementTarget)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: replacementTarget)
        harness.runNextRetry()
        _ = try await store.events(since: .distantPast)

        #expect(harness.removeAttempts == 1)
        #expect(isSymbolicLink(at: fileURL))
        #expect(try String(contentsOf: replacementTarget, encoding: .utf8) == "replacement")
        #expect(harness.errorCodes.isEmpty)
    }

    @Test func inactiveStoreDoesNotTouchExistingSearchFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let fileURL = directory.appending(path: "search-diagnostics.jsonl", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: fileURL)

        let store = SearchDiagnosticStore(directory: directory)
        _ = try await store.events(since: .distantPast)

        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "search-diagnostics.jsonl").path) == true)
    }

    @Test func legacyCleanupDoesNotFollowASymlinkedDirectory() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let target = parent.appending(path: "target")
        let link = parent.appending(path: "diagnostics")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let privateFile = target.appending(path: "search-diagnostics.jsonl")
        try Data("untouched".utf8).write(to: privateFile)
        let store = SearchDiagnosticStore(directory: link)
        store.clearOnLaunch()
        _ = try await store.events(since: .distantPast)
        #expect(try String(contentsOf: privateFile, encoding: .utf8) == "untouched")
    }

    @Test func launchRemovesDanglingSymbolicLink() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = SearchDiagnosticStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: directory.appending(path: "search-diagnostics.jsonl"),
            withDestinationURL: directory.appending(path: "missing", directoryHint: .notDirectory)
        )

        store.clearOnLaunch()
        _ = try await store.events(since: .distantPast)

        var linkExists = true
        do {
            _ = try FileManager.default.destinationOfSymbolicLink(atPath: directory.appending(path: "search-diagnostics.jsonl").path)
        } catch {
            linkExists = false
        }
        #expect(linkExists == false)
    }

    @Test func launchRemovesOnlyManagedOrphanTemporaryFiles() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let regularOrphan = managedSearchTemporaryURL(in: directory)
        let symbolicLinkOrphan = managedSearchTemporaryURL(in: directory)
        let symbolicLinkTarget = directory.appending(path: "orphan-target")
        let invalidName = directory.appending(path: ".search-diagnostics-not-a-uuid.tmp")
        let matchingDirectory = managedSearchTemporaryURL(in: directory)
        try Data("private regular".utf8).write(to: regularOrphan)
        try Data("private target".utf8).write(to: symbolicLinkTarget)
        try FileManager.default.createSymbolicLink(at: symbolicLinkOrphan, withDestinationURL: symbolicLinkTarget)
        try Data("unrelated".utf8).write(to: invalidName)
        try FileManager.default.createDirectory(at: matchingDirectory, withIntermediateDirectories: false)

        let store = SearchDiagnosticStore(directory: directory)
        store.clearOnLaunch()
        _ = try await store.events(since: .distantPast)

        #expect(FileManager.default.fileExists(atPath: regularOrphan.path) == false)
        #expect(isSymbolicLink(at: symbolicLinkOrphan) == false)
        #expect(try String(contentsOf: symbolicLinkTarget, encoding: .utf8) == "private target")
        #expect(FileManager.default.fileExists(atPath: invalidName.path))
        #expect(FileManager.default.fileExists(atPath: matchingDirectory.path))
    }

    @Test func orphanCleanupFailureIsReportedExactlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let orphan = managedSearchTemporaryURL(in: directory)
        try Data("private".utf8).write(to: orphan)
        let store = SearchDiagnosticStore(
            directory: directory,
            removeLegacyFile: { _ in throw SearchStoreTestError.injectedOrphanCleanupFailure },
            scheduleFileRemovalRetry: { _, action in action() }
        )

        store.clearOnLaunch()
        // Drain the initial attempt and three queued retries.
        var observedCleanupError = false
        for _ in 0..<4 {
            do {
                _ = try await store.events(since: .distantPast)
            } catch SearchStoreTestError.injectedOrphanCleanupFailure {
                observedCleanupError = true
                break
            }
        }

        #expect(observedCleanupError)
        #expect(try await store.events(since: .distantPast).isEmpty)
        #expect(FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test func orphanRemovedBetweenInspectionAndUnlinkDoesNotReportError() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let orphan = managedSearchTemporaryURL(in: directory)
        try Data("private".utf8).write(to: orphan)
        let store = SearchDiagnosticStore(
            directory: directory,
            removeLegacyFile: { url in
                try FileManager.default.removeItem(at: url)
                throw POSIXError(.ENOENT)
            }
        )

        store.clearOnLaunch()

        #expect(try await store.events(since: .distantPast).isEmpty)
        #expect(FileManager.default.fileExists(atPath: orphan.path) == false)
    }

    @Test func idleEventsExpireWithoutAnExportOrAnotherKeystroke() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let expired = BooleanProbe()
        let timerCheckedClock = BooleanProbe()
        let start = Date.searchDiagnosticTestNow
        let store = SearchDiagnosticStore(directory: directory, now: {
            if expired.value {
                timerCheckedClock.setTrue()
                return start.addingTimeInterval(1)
            }
            return start
        })
        store.begin()
        store.append(.fixture(timestamp: start.addingTimeInterval(-7_199.95), query: "private"))
        #expect(try await store.events(since: .distantPast).count == 1)
        expired.setTrue()
        for _ in 0..<100 {
            if timerCheckedClock.value { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(timerCheckedClock.value)
        #expect(try await store.events(since: .distantPast).isEmpty)
    }

    @Test func exactTwoHourExpiryRemovesTheEvent() async throws {
        let now = Date(timeIntervalSince1970: 7_200)
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = SearchDiagnosticStore(directory: directory, now: { now })
        store.begin()
        store.append(.fixture(timestamp: Date(timeIntervalSince1970: 0), query: "expired"))
        let events = try await store.events(since: .distantPast)
        #expect(events.isEmpty)
    }

    @Test func oneThousandAppendsRemainCompleteAndDecodable() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = SearchDiagnosticStore(
            directory: directory,
            now: { Date(timeIntervalSince1970: 20_000) }
        )
        store.begin()
        for index in 0..<1_000 {
            store.append(.fixture(
                timestamp: Date(timeIntervalSince1970: 20_000 + Double(index)),
                query: "query-\(index)"
            ))
        }

        let events = try await store.events(since: .distantPast)
        #expect(events.count == 1_000)
        #expect(events.first?.query == "query-0")
        #expect(events.last?.query == "query-999")
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let encoded = try await DiagnosticsService.encodeSearchEvents(events)
        let decoded = try encoded.split(separator: 0x0A).map {
            try JSONDecoder().decode(DiagnosticSearchEvent.self, from: Data($0))
        }
        #expect(decoded == events)
    }

    @MainActor @Test func generalReportExcludesSensitiveFilesAndTitles() async throws {
        let report = try await makeService(issue: .general).prepareReportDirectory()
        let state = try String(contentsOf: report.appending(path: "state.json"), encoding: .utf8)
        #expect(state.contains("Secret A") == false)
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "search.jsonl").path) == false)
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "thumbnails").path) == false)
    }

    @MainActor @Test func reportUsesTheConfirmedNapoleonLogArtifactName() async throws {
        let report = try await makeService(issue: .general).prepareReportDirectory()

        #expect(FileManager.default.fileExists(atPath: report.appending(path: "napoleon.log").path))
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "unified.log").path) == false)
        #expect(try manifest(at: report).included == ["napoleon.log", "state.json", "manifest.json"])
    }

    @Test func productionDiagnosticsDirectoryLivesInApplicationSupport() {
        let expected = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appending(path: "Napoleon/Diagnostics", directoryHint: .isDirectory)

        #expect(DiagnosticsService.defaultDirectory.standardizedFileURL == expected.standardizedFileURL)
    }

    @MainActor @Test func generatedDirectoriesAndArtifactsUsePrivatePermissions() async throws {
        for issue in [DiagnosticIssue.general, .search, .thumbnail] {
            let root = FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            let service = DiagnosticsService(
                directory: root,
                snapshot: snapshot,
                cachedThumbnail: { $0 == 42 ? onePixelImage() : nil },
                commands: .init(
                    exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                    encodePNG: DiagnosticCommands.live.encodePNG,
                    zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                    scheduleRemoval: { _, _ in }
                ),
                now: { Date(timeIntervalSince1970: 10_000) }
            )
            service.selectIssue(issue)
            if issue == .search {
                service.recordSearch(query: "private", results: [])
            }

            let zip = try await service.prepareReport()
            let report = zip.deletingPathExtension()
            var files = [
                report.appending(path: "napoleon.log"),
                report.appending(path: "state.json"),
                report.appending(path: "manifest.json"),
                zip
            ]
            var directories = [root, report]
            if issue == .search {
                files.append(report.appending(path: "search.jsonl"))
            } else if issue == .thumbnail {
                directories.append(report.appending(path: "thumbnails", directoryHint: .isDirectory))
                files.append(report.appending(path: "thumbnails/42.png"))
            }

            for directory in directories {
                #expect(try posixMode(at: directory) == 0o700)
            }
            for file in files {
                #expect(try posixMode(at: file) == 0o600)
            }
        }
    }

    @MainActor @Test func searchReportAddsTitlesButNotThumbnails() async throws {
        let report = try await makeService(issue: .search, query: "f").prepareReportDirectory()
        #expect(try String(contentsOf: report.appending(path: "search.jsonl")).contains("Secret A"))
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "thumbnails").path) == false)
    }

    @MainActor @Test func searchReportWritesOneDecodableEventPerLine() async throws {
        let report = try await makeService(issue: .search, query: "f").prepareReportDirectory()
        let contents = try String(contentsOf: report.appending(path: "search.jsonl"), encoding: .utf8)
        let lines = contents.split(separator: "\n")

        #expect(lines.count == 1)
        let event = try JSONDecoder().decode(DiagnosticSearchEvent.self, from: Data(lines[0].utf8))
        #expect(event.query == "f")
        #expect(event.results.map(\.windowTitle) == ["Secret A"])
    }

    @MainActor @Test func explicitSearchExportIncludesTheSameJSONLinesInARealZIP() async throws {
        let service = try await makeService(issue: .search, query: "购物", commands: .init(
            exportUnifiedLog: { try Data("synthetic".utf8).write(to: $0) },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: DiagnosticCommands.live.zip,
            scheduleRemoval: { _, _ in }
        ))
        service.recordSearch(query: "two\nlines", results: [])
        let zip = try await service.prepareReport()
        let root = zip.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = zip.deletingPathExtension()
        let extracted = root.appending(path: "extracted.jsonl")
        let result = try await DiagnosticProcessRunner(timeout: 10).run(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-p", zip.path, directory.lastPathComponent + "/search.jsonl"],
            standardOutputURL: extracted, maxOutputBytes: 16_384
        )
        #expect(result.terminationStatus == 0 && !result.outputTruncated)
        let data = try Data(contentsOf: extracted)
        #expect(try data == Data(contentsOf: directory.appending(path: "search.jsonl")))
        let events = try data.split(separator: 0x0A).map {
            try JSONDecoder().decode(DiagnosticSearchEvent.self, from: Data($0))
        }
        #expect(events.map(\.query) == ["购物", "two\nlines"])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "search-diagnostics.jsonl").path))
    }

    @MainActor @Test func thumbnailReportUsesOnlyCacheHits() async throws {
        let service = try await makeService(issue: .thumbnail, cachedIDs: [42])
        let report = try await service.prepareReportDirectory()
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "thumbnails/42.png").path))
        #expect(try manifest(at: report).missingThumbnailWindowIDs == [43])
    }

    @MainActor @Test func generalModeDoesNotCreateSensitiveSearchStorage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let searchStore = SearchDiagnosticStore(directory: directory)
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: DiagnosticCommands(
                exportUnifiedLog: { url in try Data("fixed log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { _, _ in }
            ),
            searchStore: searchStore,
            now: { Date() }
        )
        let privateWindow = WindowInfo(
            id: 42,
            pid: 10,
            appName: "Finder",
            appBundleID: "com.apple.finder",
            title: "Private"
        )
        for _ in 0..<1_000 {
            service.recordSearch(query: "secret", results: [privateWindow])
        }
        let events = try await searchStore.events(since: .distantPast)
        #expect(events.isEmpty)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "search-diagnostics.jsonl").path) == false)

        service.selectIssue(.search)
        service.recordSearch(query: "f", results: [privateWindow])
        let searchEvents = try await searchStore.events(since: .distantPast)
        #expect(searchEvents.map(\.query) == ["f"])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        service.selectIssue(.general)
        _ = try await searchStore.events(since: .distantPast)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "search-diagnostics.jsonl").path) == false)
    }

    private enum StubError: Error { case failed }

    @MainActor @Test func unifiedLogFailureStillProducesStateAndManifestError() async throws {
        let commands = DiagnosticCommands(
            exportUnifiedLog: { _ in throw StubError.failed },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
            scheduleRemoval: { _, _ in }
        )
        let service = try await makeService(issue: .general, commands: commands)
        let report = try await service.prepareReportDirectory()
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "state.json").path))
        #expect(try manifest(at: report).errors.contains("unified_log_export_failed"))
    }

    @MainActor @Test func onePNGFailureDoesNotDiscardOtherCacheHits() async throws {
        let commands = DiagnosticCommands(
            exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
            encodePNG: { image, url in
                if url.lastPathComponent == "42.png" {
                    try Data("partial png".utf8).write(to: url)
                    throw StubError.failed
                }
                try DiagnosticCommands.live.encodePNG(image, url)
            },
            zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
            scheduleRemoval: { _, _ in }
        )
        let service = try await makeService(issue: .thumbnail, cachedIDs: [42, 43], commands: commands)
        let report = try await service.prepareReportDirectory()
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "thumbnails/43.png").path))
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "thumbnails/42.png").path) == false)
        #expect(try manifest(at: report).failedThumbnailWindowIDs == [42])
    }

    @Test func liveLogExportNeverRequestsPrivateExpansion() {
        #expect(DiagnosticCommands.unifiedLogArguments == [
            "show", "--last", "2h", "--style", "compact", "--info", "--debug",
            "--predicate", "subsystem == \"com.napoleon.Napoleon\""
        ])
        #expect(DiagnosticCommands.unifiedLogArguments.contains("--privacy") == false)
        #expect(DiagnosticCommands.unifiedLogMaxBytes == 20 * 1_024 * 1_024)
    }

    @Test func processRunnerTimesOutAndReapsLongRunningProcess() async {
        let runner = DiagnosticProcessRunner(timeout: 0.02, terminationGracePeriod: 0.02)
        let startedAt = Date()

        await #expect(throws: DiagnosticProcessRunnerError.timedOut) {
            try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"]
            )
        }
        #expect(Date().timeIntervalSince(startedAt) < 1)
    }

    @Test func processRunnerStreamsOnlyUpToTheOutputCap() async throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let runner = DiagnosticProcessRunner(timeout: 1, terminationGracePeriod: 0.02)

        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/printf"),
            arguments: [String(repeating: "x", count: 4_096)],
            standardOutputURL: outputURL,
            maxOutputBytes: 64
        )

        #expect(result.outputTruncated)
        #expect(try Data(contentsOf: outputURL) == Data(repeating: 120, count: 64))
    }

    @Test func processRunnerRefusesExistingOutputWithoutStartingOrTruncating() async throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        try Data("protected".utf8).write(to: outputURL)
        let started = BooleanProbe()
        let runner = DiagnosticProcessRunner(
            timeout: 1,
            processDidStart: { started.setTrue() }
        )

        var observedError = false
        do {
            _ = try await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/printf"),
                arguments: ["replacement"],
                standardOutputURL: outputURL,
                maxOutputBytes: 64
            )
        } catch {
            observedError = true
        }

        #expect(observedError)
        #expect(started.value == false)
        #expect(try String(contentsOf: outputURL, encoding: .utf8) == "protected")
    }

    @Test func processRunnerRefusesSymbolicLinkOutputWithoutStartingOrFollowingIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appending(path: "protected.txt")
        let outputURL = directory.appending(path: "napoleon.log")
        try Data("protected".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: outputURL, withDestinationURL: target)
        let started = BooleanProbe()
        let runner = DiagnosticProcessRunner(
            timeout: 1,
            processDidStart: { started.setTrue() }
        )

        var observedError = false
        do {
            _ = try await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/printf"),
                arguments: ["replacement"],
                standardOutputURL: outputURL,
                maxOutputBytes: 64
            )
        } catch {
            observedError = true
        }

        #expect(observedError)
        #expect(started.value == false)
        #expect(try String(contentsOf: target, encoding: .utf8) == "protected")
        #expect(isSymbolicLink(at: outputURL))
    }

    @Test func processRunnerKeepsFastOutputPendingMemoryToOneFixedBlock() async throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let runner = DiagnosticProcessRunner(timeout: 1, terminationGracePeriod: 0.02)
        let cap = 256 * 1_024

        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/yes"),
            arguments: [],
            standardOutputURL: outputURL,
            maxOutputBytes: cap
        )

        let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        #expect(result.outputTruncated)
        #expect(attributes[.size] as? Int == cap)
        #expect(result.maxPendingOutputBytes <= DiagnosticProcessRunner.outputChunkBytes)
    }

    @Test func cancellingProcessRunnerTerminatesAndReapsProcess() async {
        let started = AsyncSignal()
        let runner = DiagnosticProcessRunner(
            timeout: 5,
            terminationGracePeriod: 0.02,
            processDidStart: { started.signal() }
        )
        let task = Task {
            try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"]
            )
        }

        await started.wait()
        let cancelledAt = Date()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(Date().timeIntervalSince(cancelledAt) < 1)
    }

    @Test func processRunnerBoundsOutputDrainAfterDirectProcessExits() async throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let runner = DiagnosticProcessRunner(timeout: 2, terminationGracePeriod: 0.02)
        let clock = ContinuousClock()
        let startedAt = clock.now

        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [
                "-c", "import os, time\n"
                    + "pid = os.fork()\n"
                    + "if pid:\n    os._exit(0)\n"
                    + "os.setsid()\n"
                    + "time.sleep(2)\n"
                    + "os._exit(0)"
            ],
            standardOutputURL: outputURL,
            maxOutputBytes: 64
        )

        #expect(result.terminationStatus == 0)
        #expect(result.outputTruncated)
        #expect(startedAt.duration(to: clock.now) < .milliseconds(1_500))
    }

    @MainActor @Test func truncatedUnifiedLogUsesStableManifestError() async throws {
        let commands = DiagnosticCommands(
            exportUnifiedLog: { _ in throw DiagnosticCommandError.unifiedLogTruncated },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
            scheduleRemoval: { _, _ in }
        )
        let service = try await makeService(issue: .general, commands: commands)

        let report = try await service.prepareReportDirectory()

        #expect(try manifest(at: report).errors == ["unified_log_truncated"])
    }

    @MainActor @Test func zipFailureKeepsUncompressedDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let removals = RemovalRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in
                    try Data("partial zip".utf8).write(to: zipURL)
                    throw StubError.failed
                },
                scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
            ),
            now: { Date(timeIntervalSince1970: 10_000) }
        )
        await #expect(throws: DiagnosticsServiceError.zipFailed) { try await service.prepareReport() }
        let children = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        #expect(children.contains { $0.hasDirectoryPath })
        #expect(children.contains { $0.pathExtension == "zip" })
        #expect(removals.values.last?.deadline == Date(timeIntervalSince1970: 10_000))
    }

    @MainActor @Test func publicPrepareMapsZipTimeoutToActionableStableError() async throws {
        let commands = DiagnosticCommands(
            exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: { _, _ in throw DiagnosticProcessRunnerError.timedOut },
            scheduleRemoval: { _, _ in }
        )
        let service = try await makeService(issue: .general, commands: commands)

        do {
            _ = try await service.prepareReport()
            Issue.record("Expected ZIP timeout")
        } catch {
            #expect(error is DiagnosticsServiceError)
            #expect(error.localizedDescription == "Creating the diagnostic ZIP timed out. Try again; the uncompressed report is still available.")
        }
    }

    @MainActor @Test func publicPrepareMapsZipFailureToActionableStableError() async throws {
        let commands = DiagnosticCommands(
            exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: { _, _ in throw StubError.failed },
            scheduleRemoval: { _, _ in }
        )
        let service = try await makeService(issue: .general, commands: commands)

        do {
            _ = try await service.prepareReport()
            Issue.record("Expected ZIP failure")
        } catch {
            #expect(error is DiagnosticsServiceError)
            #expect(error.localizedDescription == "Could not create the diagnostic ZIP. Try again; the uncompressed report is still available.")
        }
    }

    @MainActor @Test func publicPreparePreservesZipCancellationAndSchedulesPartialImmediately() async throws {
        let removals = RemovalRecorder()
        let commands = DiagnosticCommands(
            exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
            encodePNG: DiagnosticCommands.live.encodePNG,
            zip: { _, zipURL in
                try Data("partial".utf8).write(to: zipURL)
                throw CancellationError()
            },
            scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
        )
        let service = try await makeService(issue: .general, commands: commands)

        await #expect(throws: CancellationError.self) {
            try await service.prepareReport()
        }

        #expect(removals.values.last?.deadline == Date(timeIntervalSince1970: 10_000))
    }

    @Test func largeSearchEncodingStopsPromptlyAfterCancellation() async throws {
        let event = DiagnosticSearchEvent.fixture(
            timestamp: .searchDiagnosticTestNow,
            query: String(repeating: "private", count: 64)
        )
        let events = Array(repeating: event, count: 50_000)
        let task = Task.detached {
            try await DiagnosticsService.encodeSearchEvents(events)
        }
        await Task.yield()

        let cancelledAt = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(Date().timeIntervalSince(cancelledAt) < 0.5)
    }

    @MainActor @Test func handoffAllowsSearchToBeExplicitlyEnabledAgain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let searchStore = SearchDiagnosticStore(directory: directory, now: { Date(timeIntervalSince1970: 10_000) })
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { _, _ in }
            ),
            searchStore: searchStore,
            now: { Date(timeIntervalSince1970: 10_000) }
        )
        let window = WindowInfo(
            id: 42,
            pid: 10,
            appName: "Finder",
            appBundleID: "com.apple.finder",
            title: "Secret A"
        )

        service.selectIssue(.search)
        service.recordSearch(query: "first", results: [window])
        _ = try await service.prepareReport()
        service.reportWasHandedOff()

        service.selectIssue(.search)
        service.recordSearch(query: "second", results: [window])
        let events = try await searchStore.events(since: .distantPast)
        #expect(events.map(\.query) == ["second"])
    }

    @MainActor @Test func everyReportDirectoryGetsAnAbsoluteTwoHourRemovalDeadline() async throws {
        for issue in [DiagnosticIssue.general, .search, .thumbnail] {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            let removals = RemovalRecorder()
            let service = DiagnosticsService(
                directory: directory,
                snapshot: snapshot,
                cachedThumbnail: { _ in nil },
                commands: .init(
                    exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                    encodePNG: DiagnosticCommands.live.encodePNG,
                    zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                    scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
                ),
                now: { Date(timeIntervalSince1970: 10_000) }
            )
            service.selectIssue(issue)

            let report = try await service.prepareReportDirectory()

            #expect(removals.values == [
                .init(url: report, deadline: Date(timeIntervalSince1970: 17_200))
            ])
        }
    }

    @MainActor @Test func startupReschedulesOneHourOldSurvivorFromCreationDate() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let survivor = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: survivor, withIntermediateDirectories: true)
        let createdAt = Date(timeIntervalSince1970: 10_000)
        let restartedAt = createdAt.addingTimeInterval(3_600)
        try FileManager.default.setAttributes(
            [.creationDate: createdAt, .modificationDate: restartedAt],
            ofItemAtPath: survivor.path
        )
        let removals = RemovalRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
            ),
            now: { restartedAt }
        )

        _ = try await service.prepareReportDirectory()

        #expect(removals.values.contains { value in
            value.url.standardizedFileURL.path == survivor.standardizedFileURL.path
                && value.deadline == createdAt.addingTimeInterval(7_200)
        })
        #expect(FileManager.default.fileExists(atPath: survivor.path))
    }

    @MainActor @Test func startupSchedulesExpiredArtifactImmediatelyEvenWhenItsContentsWereUpdated() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let expired = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: expired, withIntermediateDirectories: true)
        let createdAt = Date(timeIntervalSince1970: 10_000)
        let restartedAt = createdAt.addingTimeInterval(10_800)
        try FileManager.default.setAttributes(
            [.creationDate: createdAt, .modificationDate: restartedAt],
            ofItemAtPath: expired.path
        )
        let removals = RemovalRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
            ),
            now: { restartedAt }
        )

        _ = try await service.prepareReportDirectory()

        #expect(removals.values.contains { value in
            value.url.standardizedFileURL.path == expired.standardizedFileURL.path
                && value.deadline == restartedAt
        })
    }

    @MainActor @Test func artifactDisappearingAfterEnumerationDoesNotBlockNewReport() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let oldArtifact = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldArtifact, withIntermediateDirectories: true)
        let race = DisappearingMetadataRace(victim: oldArtifact)
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { _, _ in }
            ),
            now: { Date(timeIntervalSince1970: 10_000) },
            reportResourceValues: { url in try race.resourceValues(for: url) }
        )

        let report = try await service.prepareReportDirectory()

        #expect(race.didRemoveVictim)
        #expect(FileManager.default.fileExists(atPath: report.appending(path: "napoleon.log").path))
    }

    @Test func retentionSchedulerRetriesTransientFailureThenSucceeds() {
        let harness = RetentionHarness(failuresBeforeSuccess: 1)
        let now = Date(timeIntervalSince1970: 10_000)
        let deadline = now.addingTimeInterval(100)
        let scheduler = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [1, 5],
            identityAtPath: { _ in .directoryFixture },
            removeItem: { url in try harness.remove(url) },
            schedule: { date, action in harness.schedule(date, action: action) },
            logError: { code in harness.log(code) }
        )
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)

        scheduler.scheduleRemoval(url, deadline: deadline)

        #expect(harness.removeAttempts == 2)
        #expect(harness.scheduledDates == [deadline, now.addingTimeInterval(1)])
        #expect(harness.errorCodes.isEmpty)
    }

    @Test func retentionSchedulerLogsStableErrorAfterBoundedRetries() {
        let harness = RetentionHarness(failuresBeforeSuccess: .max)
        let now = Date(timeIntervalSince1970: 10_000)
        let scheduler = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [1, 5],
            identityAtPath: { _ in .directoryFixture },
            removeItem: { url in try harness.remove(url) },
            schedule: { date, action in harness.schedule(date, action: action) },
            logError: { code in harness.log(code) }
        )
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)

        scheduler.scheduleRemoval(url, deadline: now)

        #expect(harness.removeAttempts == 3)
        #expect(harness.errorCodes == ["diagnostic_retention_delete_failed"])
    }

    @Test func retentionSchedulerTreatsOnlyFileNotFoundAsIdempotentSuccess() {
        let harness = RetentionHarness(failuresBeforeSuccess: 1, failure: .fileNotFound)
        let now = Date(timeIntervalSince1970: 10_000)
        let scheduler = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [1, 5],
            identityAtPath: { _ in .directoryFixture },
            removeItem: { url in try harness.remove(url) },
            schedule: { date, action in harness.schedule(date, action: action) },
            logError: { code in harness.log(code) }
        )
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)

        scheduler.scheduleRemoval(url, deadline: now)

        #expect(harness.removeAttempts == 1)
        #expect(harness.scheduledDates == [now])
        #expect(harness.errorCodes.isEmpty)
    }

    @Test func retentionSchedulerRetainsAcceptedRemovalUntilAttemptRuns() {
        let harness = DeferredRetentionHarness()
        let now = Date(timeIntervalSince1970: 10_000)
        var scheduler: DiagnosticRetentionScheduler? = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [],
            identityAtPath: { _ in .directoryFixture },
            removeItem: { url in harness.remove(url) },
            schedule: { date, action in harness.schedule(date, action: action) },
            logError: { _ in }
        )
        weak let retainedScheduler = scheduler
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)

        scheduler?.scheduleRemoval(url, deadline: now)
        scheduler = nil

        #expect(retainedScheduler != nil)
        harness.runScheduledAction()
        #expect(harness.removeAttempts == 1)
    }

    @Test func retentionSchedulerDoesNotDeleteSamePathReplacement() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = DeferredRetentionHarness()
        let errors = StringRecorder()
        let now = Date(timeIntervalSince1970: 10_000)
        let scheduler = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [],
            removeItem: { url in
                harness.remove(url)
                try FileManager.default.removeItem(at: url)
            },
            schedule: { date, action in harness.schedule(date, action: action) },
            logError: { code in errors.record(code) }
        )

        scheduler.scheduleRemoval(url, deadline: now)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: url.appending(path: "marker"))
        harness.runScheduledAction()

        #expect(FileManager.default.fileExists(atPath: url.appending(path: "marker").path))
        #expect(harness.removeAttempts == 0)
        #expect(errors.values == ["diagnostic_retention_identity_changed"])
    }

    @Test func retentionRetryRevalidatesIdentityBeforeRemoving() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduled = DeferredRetentionHarness()
        let removal = RetentionHarness(failuresBeforeSuccess: 1)
        let errors = StringRecorder()
        let now = Date(timeIntervalSince1970: 10_000)
        let scheduler = DiagnosticRetentionScheduler(
            now: { now },
            retryDelays: [1],
            removeItem: { url in try removal.remove(url) },
            schedule: { date, action in scheduled.schedule(date, action: action) },
            logError: { code in errors.record(code) }
        )

        scheduler.scheduleRemoval(url, deadline: now)
        scheduled.runScheduledAction()
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        scheduled.runScheduledAction()

        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(removal.removeAttempts == 1)
        #expect(errors.values == ["diagnostic_retention_identity_changed"])
    }

    @MainActor @Test func failedZipAndItsWorkingDirectoryBothGetRemovalDeadlines() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let removals = RemovalRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in
                    try Data("partial zip".utf8).write(to: zipURL)
                    throw StubError.failed
                },
                scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
            ),
            now: { Date(timeIntervalSince1970: 10_000) }
        )

        await #expect(throws: DiagnosticsServiceError.zipFailed) { try await service.prepareReport() }

        let values = removals.values
        #expect(values.count == 2)
        #expect(values.map(\.deadline) == [
            Date(timeIntervalSince1970: 17_200),
            Date(timeIntervalSince1970: 10_000)
        ])
        let report = try #require(values.first?.url)
        #expect(values.map(\.url) == [report, report.appendingPathExtension("zip")])
    }

    @MainActor @Test func successfulZipIsScheduledOnlyAfterItExistsWithPrivatePermissions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let schedules = SecureScheduleRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try Data("log".utf8).write(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { url, deadline in schedules.record(url: url, deadline: deadline) }
            ),
            now: { Date(timeIntervalSince1970: 10_000) }
        )

        let zip = try await service.prepareReport()

        let zipSchedule = try #require(schedules.values.first { $0.url == zip })
        #expect(zipSchedule.existed)
        #expect(zipSchedule.mode == 0o600)
        #expect(zipSchedule.deadline == Date(timeIntervalSince1970: 17_200))
    }

    @MainActor @Test func reportPreparationRejectsConcurrentCallsAndRecoversAfterCompletion() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let gate = FirstCallGate()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in
                    await gate.blockFirstCall()
                    try Data("log".utf8).write(to: url)
                },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { _, _ in }
            ),
            now: { Date(timeIntervalSince1970: 10_000) }
        )

        let first = Task { try await service.prepareReportDirectory() }
        await gate.waitUntilFirstCallStarts()

        await #expect(throws: DiagnosticsServiceError.reportAlreadyInProgress) {
            try await service.prepareReport()
        }

        await gate.releaseFirstCall()
        _ = try await first.value
        _ = try await service.prepareReportDirectory()
    }

    @MainActor @Test func cancellingPublicPrepareStopsWriterAndReleasesSingleFlight() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let probe = CancellableExportProbe()
        let removals = RemovalRecorder()
        let service = DiagnosticsService(
            directory: directory,
            snapshot: snapshot,
            cachedThumbnail: { _ in nil },
            commands: .init(
                exportUnifiedLog: { url in try await probe.export(to: url) },
                encodePNG: DiagnosticCommands.live.encodePNG,
                zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
                scheduleRemoval: { url, deadline in removals.record(url: url, deadline: deadline) }
            ),
            now: { Date(timeIntervalSince1970: 10_000) }
        )
        let preparation = Task { try await service.prepareReportDirectory() }
        await probe.started.wait()

        let cancelledAt = Date()
        preparation.cancel()
        await #expect(throws: CancellationError.self) {
            try await preparation.value
        }

        #expect(Date().timeIntervalSince(cancelledAt) < 0.5)
        #expect(probe.cancellationObserved)
        let managedPartial = try #require(removals.values.first)
        #expect(managedPartial.deadline == Date(timeIntervalSince1970: 17_200))
        _ = try await service.prepareReportDirectory()
    }
}

private final class RemovalRecorder: @unchecked Sendable {
    struct Value: Equatable {
        let url: URL
        let deadline: Date
    }

    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(url: URL, deadline: Date) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(.init(url: url, deadline: deadline))
    }
}

private final class SecureScheduleRecorder: @unchecked Sendable {
    struct Value: Sendable {
        let url: URL
        let deadline: Date
        let existed: Bool
        let mode: mode_t?
    }

    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] { lock.withLock { storage } }

    func record(url: URL, deadline: Date) {
        let value = Value(
            url: url,
            deadline: deadline,
            existed: FileManager.default.fileExists(atPath: url.path),
            mode: try? posixMode(at: url)
        )
        lock.withLock { storage.append(value) }
    }
}

private final class BooleanProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var value: Bool { lock.withLock { storage } }

    func setTrue() {
        lock.withLock { storage = true }
    }
}

private final class StringRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] { lock.withLock { storage } }

    func record(_ value: String) {
        lock.withLock { storage.append(value) }
    }
}

private final class DisappearingMetadataRace: @unchecked Sendable {
    private let victim: URL
    private let lock = NSLock()
    private var victimReadCount = 0
    private var removedVictim = false

    init(victim: URL) {
        self.victim = victim.standardizedFileURL
    }

    var didRemoveVictim: Bool { lock.withLock { removedVictim } }

    func resourceValues(for url: URL) throws -> URLResourceValues {
        let shouldRemove = lock.withLock {
            guard url.standardizedFileURL == victim else { return false }
            victimReadCount += 1
            guard victimReadCount == 2 else { return false }
            removedVictim = true
            return true
        }
        if shouldRemove {
            try FileManager.default.removeItem(at: url)
        }
        var uncachedURL = url
        uncachedURL.removeAllCachedResourceValues()
        return try uncachedURL.resourceValues(forKeys: [
            .creationDateKey,
            .contentModificationDateKey,
            .isDirectoryKey,
            .isRegularFileKey
        ])
    }
}

private final class RetentionHarness: @unchecked Sendable {
    enum Failure: Sendable {
        case transient
        case fileNotFound
    }

    private let lock = NSLock()
    private let failure: Failure
    private var remainingFailures: Int
    private var attempts = 0
    private var dates: [Date] = []
    private var codes: [String] = []

    init(failuresBeforeSuccess: Int, failure: Failure = .transient) {
        remainingFailures = failuresBeforeSuccess
        self.failure = failure
    }

    var removeAttempts: Int { lock.withLock { attempts } }
    var scheduledDates: [Date] { lock.withLock { dates } }
    var errorCodes: [String] { lock.withLock { codes } }

    func remove(_ url: URL) throws {
        let shouldFail = lock.withLock {
            attempts += 1
            guard remainingFailures > 0 else { return false }
            remainingFailures -= 1
            return true
        }
        if shouldFail {
            switch failure {
            case .transient:
                throw RetentionTestError.transient
            case .fileNotFound:
                throw CocoaError(.fileNoSuchFile)
            }
        }
    }

    func schedule(_ date: Date, action: @escaping @Sendable () -> Void) {
        lock.withLock { dates.append(date) }
        action()
    }

    func log(_ code: String) {
        lock.withLock { codes.append(code) }
    }
}

private final class DeferredRetentionHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    private var attempts = 0

    var removeAttempts: Int { lock.withLock { attempts } }

    func remove(_ url: URL) {
        lock.withLock { attempts += 1 }
    }

    func schedule(_ date: Date, action: @escaping @Sendable () -> Void) {
        lock.withLock { self.action = action }
    }

    func runScheduledAction() {
        let action = lock.withLock {
            defer { self.action = nil }
            return self.action
        }
        action?()
    }
}

private enum RetentionTestError: Error {
    case transient
}

private extension DiagnosticArtifactIdentity {
    static let directoryFixture = Self(device: 1, inode: 2, fileType: S_IFDIR)
}

private actor FirstCallGate {
    private var callCount = 0
    private var firstCallStarted = false
    private var isReleased = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func blockFirstCall() async {
        callCount += 1
        guard callCount == 1 else { return }

        firstCallStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilFirstCallStarts() async {
        guard !firstCallStarted else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func releaseFirstCall() {
        isReleased = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        isSignalled = true
        let waiters = waiters
        self.waiters.removeAll()
        lock.unlock()
        waiters.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isSignalled {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

private final class CancellableExportProbe: @unchecked Sendable {
    let started = AsyncSignal()

    private let lock = NSLock()
    private var callCount = 0
    private var didObserveCancellation = false

    var cancellationObserved: Bool { lock.withLock { didObserveCancellation } }

    func export(to url: URL) async throws {
        let isFirstCall = lock.withLock {
            callCount += 1
            return callCount == 1
        }
        guard isFirstCall else {
            try Data("log".utf8).write(to: url)
            return
        }

        started.signal()
        do {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try Data("late log".utf8).write(to: url)
        } catch is CancellationError {
            lock.withLock { didObserveCancellation = true }
            throw CancellationError()
        }
    }
}

private func onePixelImage() -> CGImage {
    let context = CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func snapshot() -> DiagnosticSnapshot {
    .init(
        appVersion: "0.2.0",
        appBuild: "1",
        macOSVersion: "26.0",
        architecture: "arm64",
        interfaceLanguage: "en",
        accessibilityTrusted: true,
        screenRecordingGranted: true,
        allWindowsHotkey: "⌘Tab",
        currentAppHotkey: "⌘`",
        includeOtherSpaces: false,
        includeMinimized: false,
        includeHiddenApps: false,
        pinyinSearchEnabled: true,
        groupWindowsByApplication: false,
        showDelayMs: 100,
        apps: [
            .init(
                name: "Finder",
                bundleID: "com.apple.finder",
                pid: 10,
                windowCount: 2,
                windowIDs: [42, 43]
            )
        ]
    )
}

private func manifest(at directory: URL) throws -> DiagnosticManifest {
    let data = try Data(contentsOf: directory.appending(path: "manifest.json"))
    return try JSONDecoder().decode(DiagnosticManifest.self, from: data)
}

private func posixMode(at url: URL) throws -> mode_t {
    var metadata = stat()
    guard Darwin.lstat(url.path, &metadata) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return metadata.st_mode & 0o777
}

@MainActor
private func makeService(
    issue: DiagnosticIssue,
    query: String? = nil,
    cachedIDs: Set<WindowID> = [],
    commands override: DiagnosticCommands? = nil
) async throws -> DiagnosticsService {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let commands = override ?? DiagnosticCommands(
        exportUnifiedLog: { url in try Data("fixed log".utf8).write(to: url) },
        encodePNG: DiagnosticCommands.live.encodePNG,
        zip: { _, zipURL in try Data("zip".utf8).write(to: zipURL) },
        scheduleRemoval: { _, _ in }
    )
    let service = DiagnosticsService(
        directory: directory,
        snapshot: snapshot,
        cachedThumbnail: { cachedIDs.contains($0) ? onePixelImage() : nil },
        commands: commands,
        now: { Date(timeIntervalSince1970: 10_000) }
    )
    service.selectIssue(issue)
    if let query {
        service.recordSearch(
            query: query,
            results: [
                WindowInfo(
                    id: 42,
                    pid: 10,
                    appName: "Finder",
                    appBundleID: "com.apple.finder",
                    title: "Secret A"
                )
            ]
        )
    }
    return service
}

private extension DiagnosticSearchEvent {
    static func fixture(timestamp: Date, query: String) -> Self {
        .init(
            timestamp: timestamp,
            query: query,
            results: [
                .init(
                    windowID: 42,
                    appName: "Finder",
                    bundleID: "com.apple.finder",
                    windowTitle: "Secret"
                )
            ]
        )
    }
}

private extension Date {
    static let searchDiagnosticTestNow = Date(timeIntervalSince1970: 20_000)
}

private enum SearchStoreTestError: Error {
    case injectedOrphanCleanupFailure
    case injectedSearchFileRemovalFailure
    case timedOutWaitingForRemovalAttempts(Int)
}

private final class SearchFileRemovalHarness: @unchecked Sendable {
    private let lock = NSLock()
    private let defersRetries: Bool
    private var remainingFailures: Int
    private var attempts = 0
    private var delays: [TimeInterval] = []
    private var codes: [String] = []
    private var retries: [@Sendable () -> Void] = []

    init(failuresBeforeSuccess: Int, defersRetries: Bool = false) {
        remainingFailures = failuresBeforeSuccess
        self.defersRetries = defersRetries
    }

    var removeAttempts: Int { lock.withLock { attempts } }
    var scheduledDelays: [TimeInterval] { lock.withLock { delays } }
    var errorCodes: [String] { lock.withLock { codes } }

    func remove(_ url: URL) throws {
        let shouldFail = lock.withLock {
            attempts += 1
            guard remainingFailures > 0 else { return false }
            remainingFailures -= 1
            return true
        }
        if shouldFail {
            throw SearchStoreTestError.injectedSearchFileRemovalFailure
        }
        guard Darwin.unlink(url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func schedule(_ delay: TimeInterval, action: @escaping @Sendable () -> Void) {
        let shouldRun = lock.withLock {
            delays.append(delay)
            if defersRetries {
                retries.append(action)
                return false
            }
            return true
        }
        if shouldRun { action() }
    }

    func runNextRetry() {
        let action: (@Sendable () -> Void)? = lock.withLock {
            guard !retries.isEmpty else { return nil }
            return retries.removeFirst()
        }
        action?()
    }

    func log(_ code: String) {
        lock.withLock { codes.append(code) }
    }
}

private func managedSearchTemporaryURL(in directory: URL) -> URL {
    directory.appending(path: ".search-diagnostics-\(UUID().uuidString).tmp")
}

private func waitForSearchRemovalAttempts(
    _ expectedCount: Int,
    in harness: SearchFileRemovalHarness
) async throws {
    for _ in 0..<200 {
        if harness.removeAttempts >= expectedCount { return }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    throw SearchStoreTestError.timedOutWaitingForRemovalAttempts(expectedCount)
}

private func isSymbolicLink(at fileURL: URL) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) != nil
}
