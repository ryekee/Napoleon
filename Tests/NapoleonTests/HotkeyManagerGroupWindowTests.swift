import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import Napoleon

@Suite struct HotkeyManagerGroupWindowTests {
    private let command = UInt(CGEventFlags.maskCommand.rawValue)
    private let option = UInt(CGEventFlags.maskAlternate.rawValue)
    private let shift = UInt(CGEventFlags.maskShift.rawValue)

    @MainActor @Test(arguments: [true, false])
    func contextMenuReceivesKeysWithoutCommittingOnModifierRelease(_ releasedInMenu: Bool) async throws {
        let manager = HotkeyManager(
            allWindowsChord: Chord(keyCode: UInt16(kVK_Tab), modifiers: command),
            currentAppChord: Chord(keyCode: UInt16(kVK_ANSI_Grave), modifiers: command)
        )
        let delegate = RecordingHotkeyDelegate()
        manager.delegate = delegate

        func send(_ type: CGEventType, key: Int, flags: CGEventFlags = []) throws -> Bool {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(key), keyDown: true))
            event.flags = flags
            return manager.handleTapEvent(type: type, event: event) != nil
        }

        #expect(try !send(.keyDown, key: kVK_Tab, flags: .maskCommand))
        manager.setContextMenuTracking(true)
        #expect(try send(.keyDown, key: kVK_DownArrow, flags: .maskCommand))
        if releasedInMenu {
            #expect(try send(.flagsChanged, key: kVK_Command))
        }
        manager.setContextMenuTracking(false)
        if releasedInMenu {
            #expect(try !send(.keyDown, key: kVK_Escape))
        } else {
            #expect(try send(.flagsChanged, key: kVK_Command))
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(delegate.triggers == [.allWindows])
        #expect(delegate.moves == 0)
        #expect(delegate.commits == (releasedInMenu ? 0 : 1))
        #expect(delegate.cancels == (releasedInMenu ? 1 : 0))
    }

    @Test func currentAppChordStepsInsideAllWindowsSession() {
        let chord = Chord(keyCode: 50, modifiers: command)
        let sessionChord = Chord(keyCode: 48, modifiers: command)

        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: chord,
            keyCode: 50,
            flags: command
        ) == .forward)
        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: chord,
            keyCode: 50,
            flags: command | shift
        ) == .backward)
    }

    @Test func groupStepKeepsModifiersInheritedFromAllWindowsSession() {
        let currentAppChord = Chord(keyCode: 50, modifiers: command)
        let sessionChord = Chord(keyCode: 48, modifiers: command | option)

        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: currentAppChord,
            keyCode: 50,
            flags: command | option
        ) == .forward)
        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: currentAppChord,
            keyCode: 50,
            flags: command | option | shift
        ) == .backward)
        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: currentAppChord,
            keyCode: 50,
            flags: command
        ) == nil)
    }

    @Test func groupStepDoesNotHijackCurrentAppSessionOrOtherKeys() {
        let chord = Chord(keyCode: 50, modifiers: command)
        let sessionChord = Chord(keyCode: 48, modifiers: command)

        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .currentApp,
            sessionChord: sessionChord,
            currentAppChord: chord,
            keyCode: 50,
            flags: command
        ) == nil)
        #expect(HotkeyManager.groupWindowStepDirection(
            currentTrigger: .allWindows,
            sessionChord: sessionChord,
            currentAppChord: chord,
            keyCode: 48,
            flags: command
        ) == nil)
    }
}

private final class RecordingHotkeyDelegate: HotkeyManagerDelegate {
    var triggers: [HotkeyTrigger] = []
    var moves = 0
    var commits = 0
    var cancels = 0

    func hotkeyDidTrigger(_ trigger: HotkeyTrigger) { triggers.append(trigger) }
    func hotkeyDidStepForward() {}
    func hotkeyDidStepBackward() {}
    func hotkeyDidStepWithinGroup(backward: Bool) {}
    func hotkeyDidReceiveChar(_ s: String) {}
    func hotkeyDidDeleteChar() {}
    func hotkeyDidMove(dx: Int, dy: Int) { moves += 1 }
    func hotkeyDidCancel() { cancels += 1 }
    func hotkeyDidCommit() { commits += 1 }
}
