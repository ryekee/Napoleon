import AppKit
import os

/// 进程退出时，replayd 仍需要用发起截图的进程身份完成权限核对。
/// 关闭入口后等最后一次截图真正返回，取消 Swift Task 并不能保证系统请求已结束。
@MainActor
final class ThumbnailCaptureLifecycle {
    private static let logger = Logger(subsystem: "com.napoleon.Napoleon", category: "ThumbnailCapture")
    private(set) var isStopping = false
    private let active = DispatchGroup()
    private var pendingReply: (() -> Void)?
    private var timeoutTimer: Timer?

    /// 只在主线程放行。完成信号必须从截图回调或工作线程发出，无需先回到主线程。
    func begin() -> (@Sendable () -> Void)? {
        guard !isStopping else { return nil }
        active.enter()
        return { [active] in active.leave() }
    }

    func prepareForTermination(timeout: TimeInterval = 2, reply: @escaping () -> Void) -> NSApplication.TerminateReply {
        if isStopping { return pendingReply == nil ? .terminateNow : .terminateLater }
        isStopping = true
        guard active.wait(timeout: .now()) == .timedOut else { return .terminateNow }

        pendingReply = reply
        // 从主队列调用 terminate 时，AppKit 会嵌套运行模态事件循环，主队列本身可能无法重入。
        active.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.finishTermination() }
            }
        }
        // 系统截图服务无响应也不能卡住关机或升级。
        let timer = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishTermination(timedOut: true) }
        }
        timeoutTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return .terminateLater
    }

    private func finishTermination(timedOut: Bool = false) {
        guard let reply = pendingReply else { return }
        pendingReply = nil
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        if timedOut {
            Self.logger.warning("Timed out waiting for thumbnail captures at quit")
        }
        reply()
    }
}
