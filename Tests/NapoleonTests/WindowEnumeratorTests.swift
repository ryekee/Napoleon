import ApplicationServices
import NapoleonCore
import Testing
@testable import Napoleon

@Suite struct WindowEnumeratorAggregationTests {
    private func window(_ id: WindowID, pid: ProcessID) -> WindowInfo {
        WindowInfo(id: id, pid: pid, appName: "App \(pid)", appBundleID: nil, title: "Window \(id)")
    }

    @Test func oneFailedApplicationDoesNotDiscardAnotherApplicationsWindows() {
        let success = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100)],
            handles: [:],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: nil
        )
        let failure = WindowEnumerator.ApplicationFailure(
            pid: 200,
            appName: "Stuck App",
            axErrorRawValue: -25204
        )
        let failed = WindowEnumerator.AppEnumerationResult(
            pid: 200,
            windows: [],
            handles: [:],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: failure
        )

        let result = WindowEnumerator.merge(
            appResults: [success, failed],
            windowLayerSnapshot: nil
        )

        #expect(result.appResults.first { $0.pid == 100 }?.windows.map(\.id) == [1])
        #expect(result.failedApplications == [failure])
        #expect(result.appResults.first { $0.pid == 100 }?.semanticIsComplete == true)
        #expect(result.appResults.first { $0.pid == 200 }?.semanticIsComplete == false)
    }

    @Test func explicitNonStandardLayerFiltersWindowsAndHandlesTogether() {
        let keptHandle = AXUIElementCreateSystemWide()
        let droppedHandle = AXUIElementCreateSystemWide()
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100), window(2, pid: 100)],
            handles: [1: keptHandle, 2: droppedHandle],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: nil
        )
        let layerSnapshot = WindowLayerSnapshot(
            switchableWindows: [1: 100],
            nonSwitchableWindows: [2: 100],
            onScreenWindowIDs: []
        )

        let result = WindowEnumerator.merge(
            appResults: [appResult],
            windowLayerSnapshot: layerSnapshot
        )

        #expect(result.appResults.first?.windows.map(\.id) == [1])
        #expect(Set(result.appResults.first?.handles.keys.map { $0 } ?? []) == [1])
        #expect(result.windowLayerSnapshot == layerSnapshot)
    }

    @Test func missingLayerSnapshotFailsOpen() {
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100), window(2, pid: 100)],
            handles: [:],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: nil
        )

        let result = WindowEnumerator.merge(appResults: [appResult], windowLayerSnapshot: nil)

        #expect(result.appResults.first?.windows.map(\.id) == [1, 2])
    }

    @Test func missingLayerEntryFailsOpenForSemanticAXEvidence() {
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100), window(2, pid: 100)],
            handles: [:],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: nil
        )
        let layerSnapshot = WindowLayerSnapshot(
            switchableWindows: [1: 100],
            onScreenWindowIDs: []
        )

        let result = WindowEnumerator.merge(appResults: [appResult], windowLayerSnapshot: layerSnapshot)

        #expect(result.appResults.first?.windows.map(\.id) == [1, 2])
    }

    @Test func layerIdentityMismatchCannotOverrideSemanticAXEvidence() {
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100)],
            handles: [1: AXUIElementCreateSystemWide()],
            suppressedWindows: [],
            suppressionIsComplete: true,
            failure: nil
        )
        let layerSnapshot = WindowLayerSnapshot(
            switchableWindows: [1: 999],
            onScreenWindowIDs: [1]
        )

        let result = WindowEnumerator.merge(appResults: [appResult], windowLayerSnapshot: layerSnapshot)

        #expect(result.appResults.first?.windows.map(\.id) == [1])
        #expect(Set(result.appResults.first?.handles.keys.map { $0 } ?? []) == [1])
    }

    @Test func mergesAttachedSheetsIntoTheSuppressionSetWithoutListingThem() {
        let sheet = WindowEnumerator.SuppressedWindow(
            id: 9,
            pid: 100,
            ownerID: 1,
            element: AXUIElementCreateSystemWide()
        )
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100)],
            handles: [:],
            suppressedWindows: [sheet],
            suppressionIsComplete: true,
            failure: nil
        )

        let result = WindowEnumerator.merge(appResults: [appResult], windowLayerSnapshot: nil)

        #expect(result.appResults.first?.windows.map(\.id) == [1])
        #expect(result.appResults.first?.suppressedWindows.map(\.id) == [9])
        #expect(result.appResults.first?.suppressedWindows.map(\.ownerID) == [1])
    }

    @Test func reportsAppsWhoseAttachedSheetLookupWasIncomplete() {
        let appResult = WindowEnumerator.AppEnumerationResult(
            pid: 100,
            windows: [window(1, pid: 100)],
            handles: [:],
            suppressedWindows: [],
            suppressionIsComplete: false,
            failure: nil
        )

        let result = WindowEnumerator.merge(appResults: [appResult], windowLayerSnapshot: nil)

        #expect(result.appResults.first?.semanticIsComplete == true)
        #expect(result.appResults.first?.suppressionIsComplete == false)
    }
}

@Suite struct WindowFocusIdentityTests {
    @Test func focusedAttachedSheetResolvesToItsOwnerWindow() {
        let owner = WindowInfo(id: 1, pid: 10, appName: "Notes", appBundleID: nil, title: "Note")
        let registry = CanonicalWindowRegistry(initialState: WindowState(windows: [owner]))
        let sheet = WindowEnumerator.SuppressedWindow(id: 9, pid: 10, ownerID: 1,
                                                      element: AXUIElementCreateApplication(10))
        #expect(WindowStore.suppressedOwner(sheet, pid: 10, in: registry) == 1)
        #expect(WindowStore.suppressedOwner(sheet, pid: 20, in: registry) == nil)
        #expect(WindowStore.suppressedOwner(sheet, pid: 10, in: .init()) == nil)
        #expect(WindowStore.suppressedOwner(nil, pid: 10, in: registry) == nil)
    }
}

@Suite struct ModalDialogSuppressionTests {
    @Test func modalDialogUsesTheSoleExistingWindowAsItsOwner() {
        let ownerID = WindowEnumerator.modalDialogOwnerID(
            subrole: kAXDialogSubrole,
            isModal: true,
            ownerCandidateIDs: [112]
        )

        #expect(ownerID == 112)
    }

    @Test func ambiguousModalDialogIsNotSuppressed() {
        let ownerID = WindowEnumerator.modalDialogOwnerID(
            subrole: kAXDialogSubrole,
            isModal: true,
            ownerCandidateIDs: [112, 113]
        )

        #expect(ownerID == nil)
    }
}

@Suite struct EmptyAuxiliaryDialogTests {
    @Test func dropsTheEmptyInactiveDialogReportedAlongsideTheMainWindow() {
        #expect(WindowEnumerator.isEmptyAuxiliaryDialog(
            title: "", childCount: 0,
            isMinimized: false, isModal: false, isMain: false, isFocused: false
        ))
    }

    @Test func keepsDialogsWithContentOrAnActiveWindowRole() {
        #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
            title: "Preferences", childCount: 0,
            isMinimized: false, isModal: false, isMain: false, isFocused: false
        ))
        #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
            title: "", childCount: 1,
            isMinimized: false, isModal: false, isMain: false, isFocused: false
        ))
        for flags in [
            (true, false, false, false),
            (false, true, false, false),
            (false, false, true, false),
            (false, false, false, true)
        ] {
            #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
                title: "", childCount: 0,
                isMinimized: flags.0, isModal: flags.1, isMain: flags.2, isFocused: flags.3
            ))
        }
    }

    @Test func incompleteAccessibilityReadsDoNotDiscardADialog() {
        #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
            title: nil, childCount: 0,
            isMinimized: false, isModal: false, isMain: false, isFocused: false
        ))
        #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
            title: "", childCount: nil,
            isMinimized: false, isModal: false, isMain: false, isFocused: false
        ))
        let unknownFlags: [(Bool?, Bool?, Bool?, Bool?)] = [
            (nil, false, false, false),
            (false, nil, false, false),
            (false, false, nil, false),
            (false, false, false, nil)
        ]
        for flags in unknownFlags {
            #expect(!WindowEnumerator.isEmptyAuxiliaryDialog(
                title: "", childCount: 0,
                isMinimized: flags.0, isModal: flags.1, isMain: flags.2, isFocused: flags.3
            ))
        }
    }
}

@Suite struct WindowApplicationIdentityTests {
    @Test func invalidLaunchServicesPIDUsesUniqueWindowOwner() {
        #expect(WindowApplicationIdentity.resolve(reportedPID: -1, matchingOwnerPIDs: [83316]) == 83316)
        #expect(WindowApplicationIdentity.resolve(reportedPID: 0, matchingOwnerPIDs: [42, 42, -1]) == 42)
    }

    @Test func validPIDDoesNotDependOnWindowServerVisibility() {
        #expect(WindowApplicationIdentity.resolve(reportedPID: 42, matchingOwnerPIDs: []) == 42)
        #expect(WindowApplicationIdentity.resolve(reportedPID: 42, matchingOwnerPIDs: [99]) == 42)
    }

    @Test func unresolvedOrAmbiguousIdentityNeverGuessesAProcess() {
        #expect(WindowApplicationIdentity.resolve(reportedPID: -1, matchingOwnerPIDs: []) == nil)
        #expect(WindowApplicationIdentity.resolve(reportedPID: -1, matchingOwnerPIDs: [-1, 0]) == nil)
        #expect(WindowApplicationIdentity.resolve(reportedPID: -1, matchingOwnerPIDs: [42, 99]) == nil)
    }

    @Test func liveProcessIsNotPrunedBecauseApplicationMetadataIsMissing() {
        #expect(!WindowApplicationIdentity.isConfirmedTerminated(ProcessInfo.processInfo.processIdentifier))
        #expect(WindowApplicationIdentity.isConfirmedTerminated(-1))
        #expect(WindowApplicationIdentity.isConfirmedTerminated(0))
    }
}
