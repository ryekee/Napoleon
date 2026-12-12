import AppKit
import Foundation
import Testing
import os
@testable import Napoleon

/// 测试用独立的 run loop 代替系统 event tap，不注册全局快捷键，不更改系统权限。
@MainActor
@Suite(.serialized) struct PermissionsManagerTests {
    @Test func screenRecordingIsOptionalAndPollingFollowsVisibleSurfaces() {
        var access: PermissionsManager.Access = (true, false)
        let permissions = PermissionsManager { access }
        var updates: [Bool] = []
        permissions.start { updates.append($0) }
        defer { permissions.stop() }
        #expect(!permissions.canSwitch)
        permissions.hotkeyState = .running
        #expect(permissions.canSwitch)
        #expect(!permissions.isPolling)

        permissions.setVisible(true, for: .permissions)
        permissions.setVisible(true, for: .menu)
        permissions.setVisible(false, for: .menu)
        #expect(permissions.isPolling)
        permissions.setVisible(false, for: .permissions)
        #expect(!permissions.isPolling)
        permissions.setVisible(true, for: .menu)
        #expect(permissions.isPolling)
        access.screenRecording = true
        permissions.refresh()
        #expect(!permissions.isPolling)
        #expect(updates == [true])
        access.accessibility = false
        permissions.refresh()
        permissions.refresh()
        #expect(!permissions.canSwitch)
        #expect(permissions.isPolling)
        access.accessibility = true
        permissions.refresh()
        #expect(!permissions.isPolling)
        #expect(updates == [true, false, true])
    }

    @Test func activationRefreshesAccessAndStopRemovesTheObserver() {
        var access: PermissionsManager.Access = (false, false)
        let permissions = PermissionsManager { access }
        var updates: [Bool] = []
        permissions.start { updates.append($0) }
        permissions.start { _ in Issue.record("start must be idempotent") }
        access = (true, true)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(permissions.accessibilityTrusted && permissions.screenRecordingGranted)
        #expect(!permissions.isPolling)
        #expect(updates == [false, true])
        permissions.stop()
        access = (false, false)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(updates == [false, true, false])
        #expect(permissions.accessibilityTrusted && permissions.screenRecordingGranted)
        #expect(!permissions.isPolling)
    }

    @Test func failedSetupRetriesOnceThenWaitsForExplicitRetry() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let manager = makeManager { manager in
            let index = attempts.withLock { $0 += 1; return $0 }
            if index > 2 { Self.simulateRunningTap(manager) }
        }
        let permissions = PermissionsManager { (true, false) }
        manager.onStateChanged = { [weak permissions] in permissions?.hotkeyState = $0 }
        permissions.start { manager.setEnabled($0) }
        defer { permissions.stop() }
        #expect(permissions.hotkeyState == .starting)
        try await waitUntil { permissions.hotkeyState == .unavailable }
        #expect(!permissions.canSwitch)
        for _ in 0..<20 { permissions.refresh() }
        #expect(attempts.withLock { $0 } == 2)
        permissions.refresh(retryUnavailable: true)
        try await waitUntil { permissions.canSwitch }
        #expect(!permissions.isPolling)
        #expect(attempts.withLock { $0 } == 3)
    }

    @Test func delayedStartupCannotCreateASecondWorkerOrOverrideRevocation() async throws {
        let gate = DispatchSemaphore(value: 0)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let manager = makeManager { manager in
            let index = attempts.withLock { $0 += 1; return $0 }
            if index == 1 { _ = gate.wait(timeout: .now() + 6) }
            Self.simulateRunningTap(manager)
        }
        var states: [HotkeyManager.State] = []
        manager.onStateChanged = { states.append($0) }
        defer { gate.signal(); manager.setEnabled(false) }
        manager.setEnabled(true)
        try await waitUntil { states.last == .delayed }
        manager.setEnabled(true)
        manager.setEnabled(false)
        #expect(states.last == .stopped)
        manager.setEnabled(true)
        for _ in 0..<20 { manager.setEnabled(true) }
        #expect(attempts.withLock { $0 } == 1)
        gate.signal()
        try await waitUntil { states.last == .running }
        #expect(attempts.withLock { $0 } == 2)
        #expect(states.filter { $0 == .running }.count == 1)
        manager.setEnabled(false)
        #expect(states.last == .stopped)
    }

    @Test func revocationCancelsAScheduledRetry() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let manager = makeManager { _ in attempts.withLock { $0 += 1 } }
        var states: [HotkeyManager.State] = []
        manager.onStateChanged = { states.append($0) }
        manager.setEnabled(true)
        try await waitUntil { states == [.starting, .starting] }
        manager.setEnabled(false)
        try await Task.sleep(for: .milliseconds(1_150))
        #expect(attempts.withLock { $0 } == 1)
        #expect(states.last == .stopped)
    }

    @Test func automaticRecoverySurvivesRepeatedPermissionRefreshes() async throws {
        var access: PermissionsManager.Access = (false, true)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let manager = makeManager { manager in
            let index = attempts.withLock { $0 += 1; return $0 }
            if index > 1 { Self.simulateRunningTap(manager) }
        }
        let permissions = PermissionsManager { access }
        manager.onStateChanged = { [weak permissions] in permissions?.hotkeyState = $0 }
        permissions.start { manager.setEnabled($0) }
        defer { permissions.stop() }
        #expect(attempts.withLock { $0 } == 0)
        access.accessibility = true
        permissions.refresh()
        try await waitUntil { permissions.canSwitch }
        for _ in 0..<20 { permissions.refresh(retryUnavailable: true) }
        #expect(attempts.withLock { $0 } == 2)
        access.accessibility = false
        permissions.refresh()
        #expect(!permissions.canSwitch)
        access.accessibility = true
        permissions.refresh()
        try await waitUntil { permissions.canSwitch }
        #expect(attempts.withLock { $0 } == 3)
    }

    private func makeManager(_ runTap: @escaping @Sendable (HotkeyManager) -> Void) -> HotkeyManager {
        HotkeyManager(allWindowsChord: SettingsStore.defaultAllWindowsChord,
                      currentAppChord: SettingsStore.defaultCurrentAppChord, runTap: runTap)
    }

    private nonisolated static func simulateRunningTap(_ manager: HotkeyManager) {
        let loop = CFRunLoopGetCurrent()!
        let limit = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 6, 0, 0, 0) { _ in
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopAddTimer(loop, limit, .commonModes)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            manager.tapDidStart(on: loop)
        }
        CFRunLoopRun()
        CFRunLoopTimerInvalidate(limit)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
