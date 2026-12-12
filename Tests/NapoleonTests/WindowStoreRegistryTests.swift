import NapoleonCore
import CoreGraphics
import ApplicationServices
import Testing
@testable import Napoleon

@MainActor
@Suite struct WindowStoreRegistryTests {
    @Test func snapshotIsAPureRead() {
        let initial = WindowState(
            windows: [window(1, pid: 10), window(2, pid: 20)],
            mru: MRUTracker(order: [2, 1])
        )
        let store = WindowStore(initialState: initial)

        #expect(store.snapshot().windows.map(\.id) == [2, 1])
        #expect(store.snapshot(order: MRUTracker(order: [1])).windows.map(\.id) == [1, 2])

        #expect(store.diagnosticState() == initial)
    }

    @Test func committedExactFocusUpdatesMRUImmediately() {
        let store = WindowStore(initialState: WindowState(
            windows: [window(1, pid: 10), window(2, pid: 20, onCurrentSpace: false)],
            mru: MRUTracker(order: [1, 2])
        ))

        store.recordCommittedFocus(2)

        #expect(store.diagnosticState().mru.order == [2, 1])
        #expect(store.diagnosticState().windows.first { $0.id == 2 }?.isOnCurrentSpace == true)
    }

    @Test func anAuditIsRejectedWhenOnlyItsProcessChanged() {
        #expect(WindowStore.auditResultIsCurrent(
            capturedEnvironment: 7,
            currentEnvironment: 7,
            capturedPID: 3,
            currentPID: 4
        ) == false)
        #expect(WindowStore.auditResultIsCurrent(
            capturedEnvironment: 7,
            currentEnvironment: 7,
            capturedPID: 3,
            currentPID: 3
        ))
    }

    @Test func strongSurfaceCandidatesRequireExactCurrentSpaceEvidence() {
        let frame = CGRect(x: 0, y: 40, width: 1_426, height: 912)
        let candidates = [
            screenWindow(6091, frame: frame),
            screenWindow(7329, frame: frame),
            screenWindow(8001, frame: frame),
            screenWindow(8002, frame: frame, isOnScreen: false),
            screenWindow(8003, frame: frame),
            screenWindow(8004, frame: frame)
        ]
        let layers = WindowLayerSnapshot(
            switchableWindows: [6091: 651, 7329: 651, 8001: 651, 8002: 651, 8003: 651],
            nonSwitchableWindows: [8004: 651],
            onScreenWindowIDs: [6091, 7329, 8001, 8003]
        )

        let result = WindowStore.strongSurfaceCandidates(
            screenWindows: candidates,
            layerSnapshot: layers,
            knownWindowIDs: [7329],
            suppressedWindowIDs: [8003],
            spaceIDs: { id in id == 8001 ? [] : [1] }
        )

        #expect(result.map(\.windowID) == [6091])
    }

    @Test func unknownLivenessCannotHideOrResurrectAWindow() {
        let pid: ProcessID = 420001
        let first = window(10, pid: pid)
        let store = WindowStore(initialState: WindowState(
            windows: [first, window(11, pid: pid)], mru: MRUTracker(order: [11, 10])
        ))
        let layers = WindowLayerSnapshot(switchableWindows: [10: pid], onScreenWindowIDs: [10])
        let result = WindowEnumerator.AppEnumerationResult(pid: pid, windows: [first], handles: [:],
            suppressedWindows: [], suppressionIsComplete: true, failure: nil)
        func audit(_ live: WindowPresence) {
            var presence = WindowLayerSnapshot.presence(layerSnapshot: layers,
                knownWindows: [10: pid, 11: pid], liveness: [11: live])
            store.apply(result, presence: &presence)
            store.applySurfaceMetadata(layerSnapshot: layers, screenWindows: [], presence: presence,
                capturedMembershipEpochs: [:], restrictToPreviousDesktop: false, membership: { _ in nil })
        }
        for _ in 0..<2 { audit(.unknown) }
        let visible = WindowFilter.apply(store.snapshot().windows, mode: .allWindows, scope: .init())
        #expect(visible.map(\.id) == [11, 10])
        audit(.absent)
        #expect(store.snapshot().windows.map(\.id) == [10])
        for _ in 0..<2 { audit(.unknown) }
        #expect(store.snapshot().windows.map(\.id) == [10])
        #expect(store.diagnosticState().mru.order == [11, 10])
        audit(.absent)
        #expect(store.diagnosticState().mru.order == [10])
    }

    @Test func actualScreenPresenceRequiresMatchingIdentity() {
        var a = window(1, pid: 651, onCurrentSpace: false)
        a.isMinimized = true
        let b = window(2, pid: 652, onCurrentSpace: false)
        let store = WindowStore(initialState: .init(windows: [a, b]))
        store.applySurfaceMetadata(
            layerSnapshot: .init(switchableWindows: [2: 651], onScreenWindowIDs: [2]),
            screenWindows: [screenWindow(1, frame: .zero), screenWindow(2, frame: .zero),
                            screenWindow(3, frame: .zero)], presence: [:],
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: false, membership: { _ in nil }
        )
        #expect(store.snapshot().windows.map(\.id) == [1, 2])
        #expect(store.snapshot().windows.first?.isMinimized == false)
        #expect(store.snapshot().windows.first?.isOnCurrentSpace == true)
        #expect(store.snapshot().windows.last == b)
    }

    @Test func spaceClassificationIncludesFullscreenDisplaysAndRejectsIncompleteTopologies() {
        let classifier = SpaceClassifier()
        let desktop = ["id64": 1, "type": 0], other = ["id64": 2, "type": 0]
        let fullscreen = ["ManagedSpaceID": 3, "type": 4]
        let left: [String: Any] = ["Spaces": [desktop, other], "Current Space": desktop]
        let right: [String: Any] = ["Spaces": [fullscreen], "Current Space": fullscreen]
        #expect(classifier.refresh(from: [left, right]))
        #expect(classifier.currentSpaceIsFullscreen)
        #expect(classifier.currentSpaceIDs == [1, 3])
        #expect(classifier.membership(spaceIDs: [3], previousDesktops: [1])?.current == true)
        #expect(classifier.membership(spaceIDs: [1, 3], previousDesktops: [1])?.fullscreen == true)
        #expect(classifier.membership(spaceIDs: [2], previousDesktops: [1])?.current == false)
        #expect(classifier.membership(spaceIDs: [1], previousDesktops: [1])?.onPreviousDesktop == true)
        for unknown: [Int]? in [nil, [], [42], [1, 42]] {
            #expect(classifier.membership(spaceIDs: unknown, previousDesktops: [1]) == nil)
        }
        #expect(!classifier.refresh(from: []))
        #expect(!classifier.refresh(from: [left, [:]]))
        #expect(!classifier.refresh(from: [["Spaces": [desktop], "Current Space": other]]))
        #expect(classifier.currentSpaceIDs == [1, 3])
        #expect(classifier.refresh(from: [left]))
        #expect(!classifier.currentSpaceIsFullscreen)
    }

    @Test func fullscreenEscapePreservesUnknownAndOnlyExcludesConfirmedOtherDesktops() {
        let store = WindowStore(initialState: .init(windows: (1...5).map {
            window(WindowID($0), pid: 651, onCurrentSpace: false)
        }))
        var queries: [WindowID: Int] = [:]
        store.applySurfaceMetadata(layerSnapshot: nil, screenWindows: [], presence: [:],
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: true
        ) { id in
            queries[id, default: 0] += 1
            return id == 5 ? nil : (id == 1, id == 2, id == 3)
        }
        #expect(store.snapshot().windows.map(\.id) == [1, 2, 3, 5])
        #expect(queries == [1: 1, 2: 1, 3: 1, 4: 1, 5: 1])
        #expect(store.diagnosticState().windows.count == 5)
        store.recordCommittedFocus(4)
        #expect(store.snapshot().windows.first?.id == 4)
        store.applySurfaceMetadata(layerSnapshot: nil, screenWindows: [], presence: [:],
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: false, membership: { _ in nil })
        #expect(store.snapshot().windows.count == 5)
    }

    @Test func confirmedFullscreenSurvivesUnknownMembershipButNotReusedIdentity() {
        var old = window(1, pid: 420001)
        old.isFullscreen = true
        let store = WindowStore(initialState: .init(windows: [old]))
        func audit(pid: ProcessID, fullscreen: Bool?) {
            var presence: [WindowID: WindowPresence] = [1: .absent]
            let result = WindowEnumerator.AppEnumerationResult(pid: pid, windows: [window(1, pid: pid)],
                handles: [:], suppressedWindows: [], suppressionIsComplete: true, failure: nil)
            store.apply(result, presence: &presence)
            store.applySurfaceMetadata(layerSnapshot: nil, screenWindows: [], presence: presence,
                capturedMembershipEpochs: [:], restrictToPreviousDesktop: false,
                membership: { _ in fullscreen.map { (true, $0, false) } })
        }
        audit(pid: old.pid, fullscreen: nil)
        #expect(store.snapshot().windows.first?.isFullscreen == true)
        audit(pid: old.pid, fullscreen: false)
        #expect(store.snapshot().windows.first?.isFullscreen == false)
        audit(pid: old.pid, fullscreen: true)
        #expect(store.snapshot().windows.first?.isFullscreen == true)
        audit(pid: 420002, fullscreen: nil)
        #expect(store.snapshot().windows.first?.isFullscreen == false)
        audit(pid: 420003, fullscreen: true)
        #expect(store.snapshot().windows.first?.isFullscreen == true)
        #expect(store.snapshot().windows.first?.pid == 420003)
    }

    @Test func recoveryAndProjectionShareTheSameSpaceQueryForOneAudit() throws {
        var calls: [WindowID: Int] = [:]
        let query = SpaceClassifier.queryForAudit { id in
            calls[id, default: 0] += 1
            return id == 1 ? [7] : id == 2 ? [] : nil
        }
        let windows = (1...3).map { screenWindow(WindowID($0), frame: .zero) }
        let layers = WindowLayerSnapshot(switchableWindows: [1: 651, 2: 651, 3: 651],
                                         onScreenWindowIDs: [1, 2, 3])
        let candidates = WindowStore.strongSurfaceCandidates(screenWindows: windows, layerSnapshot: layers,
            knownWindowIDs: [], suppressedWindowIDs: [], spaceIDs: query)
        #expect(candidates.map(\.windowID) == [1])
        let recovered = try #require(candidates.first)
        let store = WindowStore(initialState: .init(windows: [window(recovered.windowID, pid: recovered.pid)]))
        store.applySurfaceMetadata(layerSnapshot: layers, screenWindows: windows, presence: [:],
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: false
        ) { id in
            query(id).map { ($0.contains(7), true, false) }
        }
        #expect(store.snapshot().windows.first?.isFullscreen == true)
        #expect(query(2) == [])
        #expect(query(3) == nil)
        #expect(calls == [1: 1, 2: 1, 3: 1])
    }

    @Test func staleAuditCannotOverwriteNewerFieldsOrRejectUnrelatedChanges() throws {
        let pid: ProcessID = 420001
        let a = window(1, pid: pid), b = window(2, pid: pid)
        let store = WindowStore(initialState: .init(windows: [a, b]))
        try #require(store.beginAudit())
        store.recordTitle(1, title: "购物清单")
        store.recordMinimized(2, isMinimized: true)
        var oldTitle = a, freshTitle = b
        oldTitle.isMinimized = true
        freshTitle.title = "New title"
        let result = WindowEnumerator.AppEnumerationResult(pid: pid, windows: [oldTitle, freshTitle],
            handles: [:], suppressedWindows: [], suppressionIsComplete: true, failure: nil)
        var presence: [WindowID: WindowPresence] = [:]
        store.apply(result, presence: &presence)
        store.applySurfaceMetadata(layerSnapshot: .init(switchableWindows: [2: pid], onScreenWindowIDs: [2]),
            screenWindows: [], presence: presence, capturedMembershipEpochs: [:],
            restrictToPreviousDesktop: false, membership: { _ in nil })
        store.finishAudit()
        let windows = store.snapshot().windows
        #expect(windows[0].title == "购物清单")
        #expect(windows[0].pinyinTitle?.contains("gouwu") == true)
        #expect(windows[0].isMinimized)
        #expect(windows[1].title == "New title")
        #expect(windows[1].isMinimized)

        try #require(store.beginAudit())
        store.apply(result, presence: &presence)
        store.finishAudit()
        #expect(store.snapshot().windows == [oldTitle, freshTitle])
    }

    @Test func recentFocusAndTitleSurviveEarlierNegativeProbesWithoutChangingMRU() throws {
        let pid: ProcessID = 420001
        let store = WindowStore(initialState: .init(windows: [window(1, pid: pid), window(2, pid: pid),
                                                              window(3, pid: pid)]))
        try #require(store.beginAudit())
        store.recordTitle(1, title: "Changed")
        store.recordCommittedFocus(2)
        var presence: [WindowID: WindowPresence] = [1: .absent, 2: .absent, 3: .absent]
        store.apply(.init(pid: pid, windows: [], handles: [:], suppressedWindows: [],
                          suppressionIsComplete: true, failure: nil), presence: &presence)
        store.applySurfaceMetadata(layerSnapshot: nil, screenWindows: [], presence: presence,
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: false, membership: { _ in (false, false, false) })
        store.finishAudit()
        #expect(store.snapshot().windows.map(\.id) == [2, 1])
        #expect(store.snapshot().windows.first?.isOnCurrentSpace == true)
        #expect(store.diagnosticState().mru.order == [2, 1, 3])
    }

    @Test func recentAppHideSurvivesStaleOnScreenAndAppliesToNewTargets() throws {
        let pid: ProcessID = 420001
        let store = WindowStore(initialState: .init(windows: [window(1, pid: pid)]))
        try #require(store.beginAudit())
        store.recordHidden(pid: pid, isHidden: true)
        store.reduceFocusChange(to: 1)
        #expect(store.snapshot().windows.first?.isHiddenApp == true)
        var presence: [WindowID: WindowPresence] = [:]
        store.apply(.init(pid: pid, windows: [window(1, pid: pid), window(2, pid: pid)], handles: [:],
                          suppressedWindows: [], suppressionIsComplete: true, failure: nil), presence: &presence)
        store.applySurfaceMetadata(layerSnapshot: .init(switchableWindows: [1: pid], onScreenWindowIDs: [1]),
            screenWindows: [], presence: presence, capturedMembershipEpochs: [:],
            restrictToPreviousDesktop: false, membership: { _ in nil })
        store.finishAudit()
        #expect(store.snapshot().windows.map(\.isHiddenApp) == [true, true])
    }

    @Test func preciseFocusReplacesTheHandleEvenWhenAnOldAuditArrivesLast() throws {
        let pid: ProcessID = 420001
        let w = window(1, pid: pid)
        let store = WindowStore(initialState: .init(windows: [w]))
        let old = AXUIElementCreateApplication(pid)
        let fresh = AXUIElementCreateSystemWide()
        let result = WindowEnumerator.AppEnumerationResult(pid: pid, windows: [w], handles: [1: old],
            suppressedWindows: [], suppressionIsComplete: true, failure: nil)
        var presence: [WindowID: WindowPresence] = [:]
        try #require(store.beginAudit())
        store.reduceFocusChange(to: 1, verifiedElement: fresh)
        store.apply(result, presence: &presence)
        store.finishAudit()
        let retained = try #require(store.snapshot().handles[1])
        #expect(CFEqual(retained, fresh))
        #expect(!CFEqual(retained, old))
        #expect(store.diagnosticState().mru.order == [1])
    }

    @Test func unresolvableFocusDoesNotInvalidateUnrelatedMetadata() {
        let pid: ProcessID = 420001
        let store = WindowStore(initialState: .init(windows: [window(1, pid: pid)]))
        #expect(!store.acceptFocusedElement(AXUIElementCreateApplication(pid), pid: pid))
        store.applySurfaceMetadata(layerSnapshot: nil, screenWindows: [], presence: [:],
            capturedMembershipEpochs: [:], restrictToPreviousDesktop: false, membership: { _ in (false, false, false) })
        #expect(store.snapshot().windows.first?.isOnCurrentSpace == false)
    }

    @Test func repeatedEventsProtectOnlyTheLastValueInThisAudit() throws {
        let pid: ProcessID = 420001
        let w = window(1, pid: pid)
        let store = WindowStore(initialState: .init(windows: [w]))
        try #require(store.beginAudit())
        for i in 0..<1_000 {
            store.recordTitle(1, title: "Change \(i)")
            store.recordMinimized(1, isMinimized: i.isMultiple(of: 2))
        }
        var stale = w
        stale.isMinimized = true
        var presence: [WindowID: WindowPresence] = [1: .absent]
        store.apply(.init(pid: pid, windows: [stale], handles: [:], suppressedWindows: [],
                          suppressionIsComplete: true, failure: nil), presence: &presence)
        store.finishAudit()
        #expect(store.snapshot().windows.first?.title == "Change 999")
        #expect(store.snapshot().windows.first?.isMinimized == false)
        #expect(store.diagnosticState().mru.order == [1])
    }

    @Test func partialAuditDoesNotRegisterAnAlreadyAttachedDialogTwice() {
        let pid: ProcessID = 420001
        let owner = window(1, pid: pid)
        let dialog = window(2, pid: pid)
        let independent = window(3, pid: pid)
        let handle = AXUIElementCreateApplication(pid)
        let attached = WindowEnumerator.SuppressedWindow(id: dialog.id, pid: pid, ownerID: owner.id, element: handle)
        let store = WindowStore()
        var presence: [WindowID: WindowPresence] = [:]
        store.apply(.init(pid: pid, windows: [owner], handles: [:], suppressedWindows: [attached],
                          suppressionIsComplete: true, failure: nil), presence: &presence)
        #expect(store.snapshot().windows == [owner])
        store.apply(.init(pid: pid, windows: [owner, dialog, independent], handles: [2: handle],
                          suppressedWindows: [], suppressionIsComplete: false, failure: nil,
                          hasUnresolvedWindows: true), presence: &presence)
        #expect(store.snapshot().windows == [owner, independent])
        #expect(store.snapshot().handles[2] == nil)
        #expect(store.acceptFocusedElement(handle, pid: pid))
        #expect(store.diagnosticState().mru.order == [1, 3])
        store.apply(.init(pid: pid, windows: [owner, dialog, independent], handles: [2: handle],
                          suppressedWindows: [], suppressionIsComplete: true, failure: nil), presence: &presence)
        #expect(store.snapshot().windows.map(\.id) == [1, 3, 2])
        #expect(store.snapshot().handles[2] != nil)
    }

    private func window(
        _ id: WindowID,
        pid: ProcessID,
        onCurrentSpace: Bool = true
    ) -> WindowInfo {
        WindowInfo(
            id: id,
            pid: pid,
            appName: "App \(pid)",
            appBundleID: nil,
            title: "Window \(id)",
            isOnCurrentSpace: onCurrentSpace
        )
    }

    private func screenWindow(
        _ id: WindowID,
        frame: CGRect,
        isOnScreen: Bool = true
    ) -> ScreenWindow {
        ScreenWindow(
            windowID: id,
            pid: 651,
            appName: "Finder",
            appBundleID: "com.apple.finder",
            frame: frame,
            isOnScreen: isOnScreen
        )
    }
}
