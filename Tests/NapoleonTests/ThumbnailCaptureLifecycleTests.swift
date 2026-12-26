import AppKit
import Testing
@testable import Napoleon

@MainActor
@Suite struct ThumbnailCaptureLifecycleTests {
    @Test func idleQuitClosesTheGateWithoutDeferringTermination() async {
        let thumbnails = ThumbnailService()
        let captures = thumbnails.captureLifecycle
        thumbnails.schedulePrewarm(1)
        let reply = captures.prepareForTermination { Issue.record("Unexpected deferred reply") }
        #expect(reply == .terminateNow)
        #expect(captures.begin() == nil)
        // 退出前已排队、尚未开始的任务也不能发出截图请求。
        await Task.yield()
        #expect(await thumbnails.capture(1, targetSize: CGSize(width: 40, height: 25)) == nil)
        #expect(thumbnails.cached(1) == nil)
    }

    @Test func quitWaitsForAllCapturesAndRepliesOnlyOnce() async throws {
        let captures = ThumbnailCaptureLifecycle()
        let finishFirst = try #require(captures.begin())
        let finishSecond = try #require(captures.begin())
        var replies = 0
        let first = captures.prepareForTermination { replies += 1 }
        let repeated = captures.prepareForTermination { Issue.record("Replaced the original reply") }
        #expect(first == .terminateLater)
        #expect(repeated == .terminateLater)
        #expect(captures.begin() == nil)
        finishFirst()
        try await Task.sleep(for: .milliseconds(20))
        #expect(replies == 0)
        DispatchQueue.global().async(execute: finishSecond)
        for _ in 0..<50 where replies == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(replies == 1)
        #expect(captures.begin() == nil)
    }

    @Test func captureCanFinishInsideAppKitsModalTerminationLoop() throws {
        let captures = ThumbnailCaptureLifecycle()
        let finish = try #require(captures.begin())
        var replied = false
        let reply = captures.prepareForTermination { replied = true }
        #expect(reply == .terminateLater)
        DispatchQueue.global().async(execute: finish)

        // terminate(_:) 可以在主队列的工作项内进入嵌套循环，不能依赖另一个主队列工作项。
        let deadline = Date(timeIntervalSinceNow: 0.5)
        while !replied, Date() < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.01))
        }
        #expect(replied)
    }

    @Test func stalledCaptureCannotBlockQuitOrReplyAgainAfterTimeout() async throws {
        let captures = ThumbnailCaptureLifecycle()
        let finish = try #require(captures.begin())
        var replies = 0
        let reply = captures.prepareForTermination(timeout: 0.03) { replies += 1 }
        #expect(reply == .terminateLater)
        #expect(replies == 0)
        for _ in 0..<100 where replies == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(replies == 1)
        finish()
        try await Task.sleep(for: .milliseconds(20))
        #expect(replies == 1)
        #expect(captures.begin() == nil)
    }
}
