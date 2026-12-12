import CoreGraphics
import Foundation
import Testing
@testable import Napoleon

@Suite struct WindowLayerFilterTests {
    private func entry(
        id: Int,
        pid: Int = 100,
        layer: Int = 0,
        onScreen: Bool? = nil
    ) -> [String: Any] {
        var value: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: id),
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowLayer as String: NSNumber(value: layer),
            kCGWindowAlpha as String: NSNumber(value: 1),
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 800, "Height": 600],
            kCGWindowName as String: "Window \(id)"
        ]
        if let onScreen {
            value[kCGWindowIsOnscreen as String] = NSNumber(value: onScreen)
        }
        return value
    }

    @Test func keepsStandardLayerAndDropsFloatingPetWindow() {
        let raw: [[String: Any]] = [
            entry(id: 73),
            entry(id: 226, layer: 3)
        ]

        #expect(WindowLayerFilter.switchableWindows(from: raw) == [73: 100])
    }

    @Test func malformedEntriesFailClosedIndividually() {
        let raw: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: 1)],
            [kCGWindowLayer as String: NSNumber(value: 0)]
        ]
        #expect(WindowLayerFilter.switchableWindows(from: raw).isEmpty)
    }

    @Test func oneSnapshotSeparatesSwitchableAndPositivelyOnScreenWindows() throws {
        let snapshot = try #require(WindowLayerFilter.snapshot(from: [
            entry(id: 73, onScreen: true),
            entry(id: 74, onScreen: false),
            entry(id: 226, layer: 3, onScreen: true)
        ]))

        #expect(snapshot.switchableWindows == [73: 100, 74: 100])
        #expect(snapshot.nonSwitchableWindows == [226: 100])
        #expect(snapshot.onScreenWindowIDs == [73])
        #expect(snapshot.permitsSemanticWindow(id: 73, pid: 100))
        #expect(snapshot.permitsSemanticWindow(id: 999, pid: 100))
        #expect(!snapshot.permitsSemanticWindow(id: 226, pid: 100))
        #expect(snapshot.permitsSemanticWindow(id: 226, pid: 999))
    }

    @Test func missingOnScreenKeyIsNotTreatedAsPositiveEvidence() throws {
        let snapshot = try #require(WindowLayerFilter.snapshot(from: [entry(id: 73)]))

        #expect(snapshot.switchableWindows == [73: 100])
        #expect(snapshot.onScreenWindowIDs.isEmpty)
    }

    @Test func deadHandleOverridesAStaleWindowServerSurface() throws {
        let snapshot = try #require(WindowLayerFilter.snapshot(from: [
            entry(id: 73),
            entry(id: 74),
            entry(id: 77, pid: 400, layer: 3)
        ]))

        let presence = WindowLayerSnapshot.presence(
            layerSnapshot: snapshot,
            knownWindows: [73: 100, 75: 200, 76: 300, 77: 300],
            liveness: [73: .absent, 75: .present, 76: .unknown, 77: .present]
        )
        #expect(presence == [73: .absent, 75: .present, 76: .unknown, 77: .absent])
        #expect(WindowLayerSnapshot.presence(
            layerSnapshot: nil, knownWindows: [73: 100], liveness: [73: .absent]
        ) == [73: .absent])
        #expect(WindowLayerSnapshot.presence(
            layerSnapshot: nil, knownWindows: [73: 100], liveness: [73: .unknown]
        ) == [73: .unknown])
    }

    @Test func staleSurfaceCannotRescueAnUnknownHandleAndReusedIDIsRejected() {
        let layers = WindowLayerSnapshot(switchableWindows: [1: 100, 2: 999], onScreenWindowIDs: [1, 2])
        let presence = WindowLayerSnapshot.presence(
            layerSnapshot: layers, knownWindows: [1: 100, 2: 100], liveness: [1: .unknown, 2: .present]
        )
        #expect(presence == [1: .unknown, 2: .absent])
    }

    @Test func snapshotFailsOpenWhenNoSwitchableWindowsCanBeRead() {
        #expect(WindowLayerFilter.snapshot(from: [entry(id: 226, layer: 3, onScreen: true)]) == nil)
    }
}
