import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// 触发类型：全局窗口切换 vs 当前 App 窗口切换。
/// pid 由主线程 Controller 解析（Task 8+），tap 回调不查、保持廉价。
enum HotkeyTrigger: Equatable {
    case allWindows
    case currentApp
}

enum GroupWindowStepDirection: Equatable {
    case forward
    case backward
}

/// HotkeyManager 的语义化输出：session 触发/提交（Task 7）+ session 内 Tab 循环/字符/方向键/取消（Task 8）。
protocol HotkeyManagerDelegate: AnyObject {
    func hotkeyDidTrigger(_ trigger: HotkeyTrigger)
    func hotkeyDidStepForward()
    func hotkeyDidStepBackward()
    func hotkeyDidStepWithinGroup(backward: Bool)
    func hotkeyDidReceiveChar(_ s: String)
    func hotkeyDidDeleteChar()
    func hotkeyDidMove(dx: Int, dy: Int)
    func hotkeyDidCancel()
    func hotkeyDidCommit()
}

/// CGEventTap 封装：在专用线程上拦截并吞掉配置的触发快捷键（默认 Cmd+Tab / Cmd+`），
/// session 激活期间吞掉全部按键（语义化留给 Task 8），修饰键释放时提交。
///
/// 线程模型：
/// - tap 本身、其 CFMachPort/RunLoopSource、以及 session 状态机（`sessionActive`/`currentTrigger`/
///   `currentChord`）只在专用 `Thread`（"com.napoleon.hotkey-tap"）里创建和读写 —— 因为 CGEventTap
///   回调本就同步运行在建它的那个线程的 run loop 上，绝不能挂主线程（会拖慢/丢失全系统键盘输入）。
/// - 生命周期和 UI 回调由主线程管理。快捷键、录制状态与菜单状态用短锁传递。
/// - delegate 回调一律通过 `DispatchQueue.main.async` 派发。tap 线程不直接碰 delegate / UI。
final class HotkeyManager: @unchecked Sendable {
    @MainActor weak var delegate: HotkeyManagerDelegate?

    private static let logger = Logger(subsystem: "com.napoleon.Napoleon", category: "HotkeyManager")

    // MARK: - Shared chord state (main thread writes via updateChords; tap thread reads in callback)

    private let chordState: OSAllocatedUnfairLock<(allWindows: Chord, currentApp: Chord)>

    /// 录制快捷键时原样放行按键，保留原有的 event tap。
    private let suspendedState = OSAllocatedUnfairLock(initialState: false)

    private enum ContextMenuInput {
        case inactive
        case tracking
        case dismissed
    }

    private let contextMenuInput = OSAllocatedUnfairLock(initialState: ContextMenuInput.inactive)

    /// Give AppKit the menu's keystrokes. If the chord ends during tracking, Escape can
    /// still dismiss the mouse-operable switcher after the menu exits.
    func setContextMenuTracking(_ tracking: Bool) {
        contextMenuInput.withLock { state in
            if tracking {
                state = .tracking
            } else if state == .tracking {
                state = .dismissed
            }
        }
    }

    enum State { case stopped, starting, delayed, running, unavailable }

    @MainActor var onStateChanged: ((State) -> Void)?
    @MainActor private var wantsTap = false
    @MainActor private var tapThread: Thread?
    @MainActor private var tapThreadRunLoop: CFRunLoop?
    @MainActor private var pendingRetry: DispatchWorkItem?
    private let runTap: @Sendable (HotkeyManager) -> Void
    private var tap: CFMachPort?

    // MARK: - Session state — mutated ONLY inside the tap callback, i.e. only on the tap thread.

    private var sessionActive = false
    private var currentTrigger: HotkeyTrigger?
    private var currentChord: Chord?
    /// tap 线程拥有的会话序号 + 一份加锁镜像。UI 请求取消时先拿到“当前是哪一轮”，排到 tap
    /// run loop 的 block 只取消同一轮，避免极端时序下误伤紧接着开始的新会话。
    private var nextSessionID: UInt64 = 0
    private var currentSessionID: UInt64?
    private let activeSessionIDState = OSAllocatedUnfairLock<UInt64?>(initialState: nil)

    // MARK: - Session watchdog (Task 9) — a session-scoped repeating CFRunLoopTimer, created and
    // invalidated ONLY on the tap thread (same thread that owns the session state above, so no lock
    // is needed). It exists solely to guard against a lost commit-flagsChanged event (e.g. suppressed
    // by secure input, or dropped under system jitter) leaving `sessionActive` stuck true, which would
    // make the tap swallow every keystroke forever. It is NOT a permanent/idle-polling timer — it is
    // only ever alive while `sessionActive == true`.

    private static let watchdogInterval: CFTimeInterval = 0.18
    private var watchdogTimer: CFRunLoopTimer?

    init(
        allWindowsChord: Chord, currentAppChord: Chord,
        runTap: @escaping @Sendable (HotkeyManager) -> Void = { $0.runOnTapThread() }
    ) {
        self.runTap = runTap
        self.chordState = OSAllocatedUnfairLock(initialState: (allWindows: allWindowsChord, currentApp: currentAppChord))
    }

    /// 主线程调用，更新触发快捷键（例如用户在设置里改了绑定）。tap 线程下次判定时会读到新值。
    func updateChords(allWindows: Chord, currentApp: Chord) {
        chordState.withLock { state in
            state = (allWindows, currentApp)
        }
    }

    private func snapshotChords() -> (allWindows: Chord, currentApp: Chord) {
        chordState.withLock { $0 }
    }

    /// Task 21：设置界面开始/结束录制快捷键时调用（主线程）。挂起期间所有键盘事件原样放行，
    /// 见 `suspendedState` 的说明。幂等，重复调用安全。
    func setSuspended(_ suspended: Bool) {
        suspendedState.withLock { $0 = suspended }
    }

    /// The controller dismisses its panel independently. Cancel only the matching tap
    /// session so a mouse action cannot leave keys captured until the modifier is released.
    @MainActor func cancelActiveSession() {
        dispatchPrecondition(condition: .onQueue(.main))
        contextMenuInput.withLock { $0 = .inactive }
        guard let runLoop = tapThreadRunLoop else { return }
        guard let requestedSessionID = activeSessionIDState.withLock({ state -> UInt64? in
            let id = state
            state = nil
            return id
        }) else {
            return
        }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self,
                  self.sessionActive,
                  self.currentSessionID == requestedSessionID
            else {
                return
            }
            self.resetSession()
        }
        CFRunLoopWakeUp(runLoop)
    }

    private func isSuspended() -> Bool {
        suspendedState.withLock { $0 }
    }

    // MARK: - Tap lifetime

    /// 主线程保留唯一的工作线程，直到它完成清理。取消尚未建好的 tap 也不能提前启动下一轮。
    @MainActor
    func setEnabled(_ enabled: Bool) {
        wantsTap = enabled
        guard enabled else {
            pendingRetry?.cancel()
            pendingRetry = nil
            tapThread?.cancel()
            if let tapThreadRunLoop {
                CFRunLoopStop(tapThreadRunLoop)
                CFRunLoopWakeUp(tapThreadRunLoop)
                delegate?.hotkeyDidCancel()
            }
            onStateChanged?(.stopped)
            return
        }
        guard tapThread == nil, pendingRetry == nil else { return }
        startTap(retryOnce: true)
    }

    @MainActor
    private func startTap(retryOnce: Bool) {
        onStateChanged?(.starting)
        let worker = Thread { [weak self] in
            guard let self else { return }
            if !Thread.current.isCancelled { self.runTap(self) }
            DispatchQueue.main.async { self.tapDidExit(retryOnce: retryOnce) }
        }
        worker.name = "com.napoleon.hotkey-tap"
        worker.qualityOfService = .userInteractive
        tapThread = worker
        worker.start()

        // 超时只更新界面。线程仍在创建系统资源时，不能清空引用或再建一条线程。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak worker] in
            guard let self, let worker, self.tapThread === worker, !worker.isCancelled,
                  self.tapThreadRunLoop == nil else { return }
            Self.logger.error("Hotkey listener startup timed out")
            self.onStateChanged?(.delayed)
        }
    }

    /// 从已经运转的专用 run loop 报告就绪。授权在启动途中被撤销时，直接结束本轮。
    func tapDidStart(on runLoop: CFRunLoop) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsTap, self.tapThread?.isCancelled == false else {
                CFRunLoopStop(runLoop)
                return
            }
            self.tapThreadRunLoop = runLoop
            self.onStateChanged?(.running)
            Self.logger.notice("Hotkey listener running")
        }
    }

    @MainActor
    private func tapDidExit(retryOnce: Bool) {
        let cancelled = tapThread?.isCancelled == true
        let wasRunning = tapThreadRunLoop != nil
        tapThreadRunLoop = nil
        tapThread = nil
        guard wantsTap else { return }
        if cancelled {
            // 撤销后迅速重新授权，等待上一轮 teardown 完成才启动。
            startTap(retryOnce: true)
            return
        }
        if wasRunning { delegate?.hotkeyDidCancel() }
        guard retryOnce else {
            onStateChanged?(.unavailable)
            return
        }
        onStateChanged?(.starting)
        let retry = DispatchWorkItem { [weak self] in
            guard let self, self.wantsTap, self.tapThread == nil else { return }
            self.pendingRetry = nil
            self.startTap(retryOnce: false)
        }
        pendingRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: retry)
    }

    private func runOnTapThread() {
        guard AXIsProcessTrusted() else { return }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)
        guard let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Self.logger.error("CGEvent.tapCreate failed")
            return
        }
        defer { CFMachPortInvalidate(createdTap) }
        guard !Thread.current.isCancelled,
              let source = CFMachPortCreateRunLoopSource(nil, createdTap, 0),
              let runLoop = CFRunLoopGetCurrent() else { return }
        tap = createdTap
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self, self.enableTap() else {
                CFRunLoopStop(runLoop)
                return
            }
            self.tapDidStart(on: runLoop)
        }
        CFRunLoopRun()
        resetSession()
        contextMenuInput.withLock { $0 = .inactive }
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        tap = nil
    }

    private func enableTap() -> Bool {
        guard !Thread.current.isCancelled, let tap, CFMachPortIsValid(tap) else { return false }
        CGEvent.tapEnable(tap: tap, enable: true)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    // MARK: - Callback logic (invoked from the C trampoline below; always runs on the tap thread)

    func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Self.logger.warning("Tap disabled (rawValue=\(type.rawValue, privacy: .public)) — re-enabling")
            if !enableTap() { CFRunLoopStop(CFRunLoopGetCurrent()) }
            return nil
        }

        // Task 21：录制期挂起——一律放行。若挂起时恰好有活跃 session（正常路径下不会发生：设置
        // 窗口要成为 key window，用户不可能同时按住 Cmd+Tab；这里防的是异常时序），先把它干净地
        // 结束掉，避免 session 卡在 active 状态导致挂起解除后所有按键继续被吞。
        if isSuspended() || Thread.current.isCancelled {
            if sessionActive {
                cancelSession()
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = UInt(event.flags.rawValue)
        let menuInput = contextMenuInput.withLock { $0 }

        if menuInput == .tracking {
            if type == .flagsChanged, let chord = currentChord, (flags & chord.modifiers) != chord.modifiers {
                endSession()
            }
            return Unmanaged.passUnretained(event)
        }

        if !sessionActive {
            let chords = snapshotChords()
            if type == .keyDown {
                if menuInput == .dismissed, Int(keyCode) == kVK_Escape {
                    contextMenuInput.withLock { $0 = .inactive }
                    dispatch { $0.hotkeyDidCancel() }
                    return nil
                }
                if chords.allWindows.matches(keyCode: keyCode, flags: flags) {
                    beginSession(trigger: .allWindows, chord: chords.allWindows)
                    return nil
                }
                if chords.currentApp.matches(keyCode: keyCode, flags: flags) {
                    beginSession(trigger: .currentApp, chord: chords.currentApp)
                    return nil
                }
                // Fix O2: intercept "<chord> + Shift" (e.g. Cmd+Shift+Tab when the configured chord
                // is Cmd+Tab) as an immediate reverse-step, instead of letting it pass through to the
                // system's own reverse app-switcher. The session still begins on the BASE chord so
                // commit still fires on the base chord's modifier release, exactly like the exact-match
                // path above. Skipped for a chord that already includes Shift in its own modifiers, so
                // a user-configured Shift chord isn't given a second, redundant Shift-augmented meaning.
                if let (trigger, chord) = shiftAugmentedMatch(chords: chords, keyCode: keyCode, flags: flags) {
                    beginSession(trigger: trigger, chord: chord)
                    dispatch { $0.hotkeyDidStepBackward() }
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Session active.
        if type == .flagsChanged {
            // Commit when the triggering chord's modifiers are no longer all held.
            if let chord = currentChord, (flags & chord.modifiers) != chord.modifiers {
                endSession()
            }
            // Fix Y2: pass through ALL in-session flagsChanged events (committing or not), not just
            // the commit one. Swallowing a non-commit flagsChanged (e.g. Shift-up while Cmd is still
            // held — reachable via the O2 Cmd+Shift+Tab interception above, which begins the session
            // on the BASE chord while Shift is already down) would leave the frontmost app never
            // having seen the matching Shift-down, i.e. an orphan modifier-up. Passing all of them
            // through avoids that while leaving commit semantics unchanged.
            return Unmanaged.passUnretained(event)
        }

        // Everything else inside a session is swallowed unconditionally (this is what keeps e.g.
        // Cmd+W/Cmd+Q from leaking to the foreground app while the switcher's modal session is
        // active) — keyUp dispatches nothing, keyDown gets semantic dispatch below.
        if type == .keyDown {
            dispatchSessionKeyDown(keyCode: keyCode, flags: flags)
        }
        return nil
    }

    /// Fix O2: if `flags` matches a configured chord's modifiers augmented with Shift (and that
    /// chord doesn't already include Shift itself), returns the trigger + BASE (non-augmented) chord
    /// to begin the session with.
    private func shiftAugmentedMatch(
        chords: (allWindows: Chord, currentApp: Chord),
        keyCode: UInt16,
        flags: UInt
    ) -> (HotkeyTrigger, Chord)? {
        let shiftBit = UInt(CGEventFlags.maskShift.rawValue)
        for (trigger, chord) in [(HotkeyTrigger.allWindows, chords.allWindows), (HotkeyTrigger.currentApp, chords.currentApp)] {
            guard chord.modifiers & shiftBit == 0 else { continue }
            let shiftVariant = Chord(keyCode: chord.keyCode, modifiers: chord.modifiers | shiftBit)
            if shiftVariant.matches(keyCode: keyCode, flags: flags) {
                return (trigger, chord)
            }
        }
        return nil
    }

    /// session 内 keyDown 的语义化派发。调用方（`handleTapEvent`）已经 `return nil` 吞掉了这个事件——
    /// 这里只决定该回调 delegate 的哪个方法，不影响吞键与否。
    ///
    /// Tab autorepeat（长按连续翻页）：这个函数只在 `sessionActive == true` 时被调用（见上方
    /// `handleTapEvent` 的 session-外/session-内分流），所以无论触发键的这次 keyDown 是首次按下还是
    /// autorepeat 重复触发，都走同一条 `keyCode == currentChord?.keyCode` 分支，天然会重复派发
    /// forward/backward——同时也天然不可能重新触达上面 session-外的 `hotkeyDidTrigger` 判定。
    private func dispatchSessionKeyDown(keyCode: UInt16, flags: UInt) {
        let shift = flags & UInt(CGEventFlags.maskShift.rawValue) != 0

        if let direction = Self.groupWindowStepDirection(
            currentTrigger: currentTrigger,
            sessionChord: currentChord,
            currentAppChord: snapshotChords().currentApp,
            keyCode: keyCode,
            flags: flags
        ) {
            dispatch { $0.hotkeyDidStepWithinGroup(backward: direction == .backward) }
            return
        }

        if keyCode == currentChord?.keyCode {
            dispatch { delegate in
                shift ? delegate.hotkeyDidStepBackward() : delegate.hotkeyDidStepForward()
            }
            return
        }

        switch Int(keyCode) {
        case kVK_Escape:
            cancelSession()
        case kVK_Delete:
            dispatch { $0.hotkeyDidDeleteChar() }
        case kVK_LeftArrow:
            dispatch { $0.hotkeyDidMove(dx: -1, dy: 0) }
        case kVK_RightArrow:
            dispatch { $0.hotkeyDidMove(dx: 1, dy: 0) }
        case kVK_DownArrow:
            dispatch { $0.hotkeyDidMove(dx: 0, dy: 1) }
        case kVK_UpArrow:
            dispatch { $0.hotkeyDidMove(dx: 0, dy: -1) }
        default:
            if let s = KeyTranslator.shared.character(keyCode: keyCode, shift: shift), !s.isEmpty {
                dispatch { $0.hotkeyDidReceiveChar(s) }
            }
        }
    }

    /// 全窗口 session 中再次按“当前 App 窗口”快捷键（默认 ⌘+`）时，不启动第二个 session，
    /// 而是把它路由为所选聚合组内的窗口循环；Shift 变体按 macOS 惯例反向循环。
    static func groupWindowStepDirection(
        currentTrigger: HotkeyTrigger?,
        sessionChord: Chord?,
        currentAppChord: Chord,
        keyCode: UInt16,
        flags: UInt
    ) -> GroupWindowStepDirection? {
        guard currentTrigger == .allWindows, let sessionChord else { return nil }

        // 全窗口快捷键可能含额外修饰键（例如 ⌥⌘Tab）。这些键在 session 存续期间必须继续按住，
        // 因而组内切换应匹配「当前 App chord + session chord」的并集；否则默认 ⌘` 会因为仍按着
        // ⌥ 而被误当成普通搜索字符。
        let forwardChord = Chord(
            keyCode: currentAppChord.keyCode,
            modifiers: currentAppChord.modifiers | sessionChord.modifiers
        )
        if forwardChord.matches(keyCode: keyCode, flags: flags) {
            return .forward
        }

        let shiftBit = UInt(CGEventFlags.maskShift.rawValue)
        guard forwardChord.modifiers & shiftBit == 0 else { return nil }
        let reverseChord = Chord(
            keyCode: forwardChord.keyCode,
            modifiers: forwardChord.modifiers | shiftBit
        )
        return reverseChord.matches(keyCode: keyCode, flags: flags) ? .backward : nil
    }

    private func dispatch(_ call: @escaping (HotkeyManagerDelegate) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tapThread?.isCancelled != true, let delegate = self.delegate else { return }
            call(delegate)
        }
    }

    private func beginSession(trigger: HotkeyTrigger, chord: Chord) {
        contextMenuInput.withLock { $0 = .inactive }
        sessionActive = true
        currentTrigger = trigger
        currentChord = chord
        nextSessionID &+= 1
        currentSessionID = nextSessionID
        activeSessionIDState.withLock { $0 = currentSessionID }

        if InputSafetyMonitor.isSecureInputEnabled {
            Self.logger.warning("secure input active — key events may be suppressed")
        }

        scheduleWatchdog()

        dispatch { $0.hotkeyDidTrigger(trigger) }
    }

    private func resetSession() {
        invalidateWatchdog()
        sessionActive = false
        currentTrigger = nil
        currentChord = nil
        currentSessionID = nil
        activeSessionIDState.withLock { $0 = nil }
    }

    private func cancelSession() {
        resetSession()
        contextMenuInput.withLock { $0 = .inactive }
        dispatch { $0.hotkeyDidCancel() }
    }

    private func endSession() {
        resetSession()
        let shouldCommit = contextMenuInput.withLock { state in
            guard state != .tracking else { return false }
            state = .inactive
            return true
        }
        guard shouldCommit else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tapThread?.isCancelled != true,
                  self.contextMenuInput.withLock({ $0 == .inactive }) else { return }
            if self.isSuspended() {
                self.delegate?.hotkeyDidCancel()
            } else {
                self.delegate?.hotkeyDidCommit()
            }
        }
    }

    // MARK: - Session watchdog (Task 9)

    /// 在 tap 线程当前的 run loop 上调度一个重复 timer——`beginSession` 总是在 tap 回调内被调用，
    /// 所以 `CFRunLoopGetCurrent()` 此刻就是 `tapThreadRunLoop`。
    private func scheduleWatchdog() {
        invalidateWatchdog()
        let interval = Self.watchdogInterval
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + interval,
            interval,
            0,
            0
        ) { [weak self] _ in
            self?.watchdogTick()
        }
        guard let timer else { return }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        watchdogTimer = timer
    }

    private func invalidateWatchdog() {
        guard let watchdogTimer else { return }
        CFRunLoopTimerInvalidate(watchdogTimer)
        self.watchdogTimer = nil
    }

    /// 定时 tick（tap 线程）：读真实修饰键状态，若触发 chord 的修饰键其实已经不再全部按住却没能走到
    /// `handleTapEvent` 里的 flagsChanged 提交分支（commit 事件被丢/被 secure input 抑制/系统抖动），
    /// 就当作提交事件丢失来强制解锁——否则 `sessionActive` 会永远卡在 true，tap 吞掉所有按键。
    ///
    /// 正常 session 期间（Cmd 真的按住）不会误触发：`real` 里 Cmd 位仍是 1，
    /// `(real & chord.modifiers) == chord.modifiers` 成立，本次 tick 什么也不做。
    private func watchdogTick() {
        guard sessionActive, let chord = currentChord else {
            invalidateWatchdog()
            return
        }
        if isSuspended() || Thread.current.isCancelled {
            cancelSession()
            return
        }
        let real = UInt(CGEventSource.flagsState(.combinedSessionState).rawValue)
        if (real & chord.modifiers) != chord.modifiers {
            Self.logger.warning("watchdog force-commit — trigger chord modifiers released without a flagsChanged commit event")
            endSession()
        }
    }
}

// MARK: - C callback trampoline
//
// Must be a global function (or static method) with no captures so it satisfies the `@convention(c)`
// CGEventTapCallBack type — the HotkeyManager instance is recovered from `refcon`, which was seeded with
// `Unmanaged.passUnretained(self).toOpaque()` when the tap was created.

private func hotkeyEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
    return manager.handleTapEvent(type: type, event: event)
}
