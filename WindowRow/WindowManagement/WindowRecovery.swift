import CoreGraphics
import Foundation

struct WindowRecovery {
    private var retryAfter: [pid_t: TimeInterval] = [:]

    private struct FrameRetry {
        let deadline: TimeInterval
        var pending = true
    }

    private var frameRetry: [pid_t: FrameRetry] = [:]

    var hasFrameRetry: Bool {
        frameRetry.contains { $0.value.pending && !isWaiting($0.key) }
    }

    /// The slide may already be stationary when its last write times out.
    /// Request one more render, even if the latest layout now needs no writes.
    mutating func takeFrameRetry(now: TimeInterval) -> Bool {
        var due = false
        for (pid, retry) in frameRetry where retry.pending && now >= retry.deadline && !isWaiting(pid) {
            frameRetry[pid]?.pending = false
            due = true
        }
        return due
    }

    var hasPending: Bool { !retryAfter.isEmpty || !frameRetry.isEmpty }

    func canMove(_ pid: pid_t, now: TimeInterval) -> Bool {
        !isWaiting(pid) && now >= (frameRetry[pid]?.deadline ?? now)
    }

    mutating func missedFrame(_ pid: pid_t, now: TimeInterval) {
        if frameRetry[pid] == nil {
            frameRetry[pid] = FrameRetry(deadline: now + 0.016)
        } else {
            deferUntilScan(pid, now: now)
        }
    }

    mutating func moved(_ pid: pid_t) {
        frameRetry[pid] = nil
    }

    /// A repeatedly busy app gets a fresh probe as
    /// soon as the gesture settles. Keep an existing longer timeout intact.
    mutating func deferUntilScan(_ pid: pid_t, now: TimeInterval) {
        retryAfter[pid] = max(retryAfter[pid] ?? now, now)
    }

    mutating func timedOut(_ pid: pid_t, now: TimeInterval) {
        retryAfter[pid] = now + 1
    }

    func canScan(_ pid: pid_t, now: TimeInterval) -> Bool {
        guard let deadline = retryAfter[pid] else { return true }

        return now >= deadline
    }

    /// Only a new scan may resume writes, using fresh AX handles and geometry.
    mutating func finishScan(startedAt now: TimeInterval) {
        frameRetry.removeAll()
        retryAfter = retryAfter.filter { $0.value > now }
    }

    func isWaiting(_ pid: pid_t) -> Bool {
        retryAfter[pid] != nil
    }

    /// A busy app can miss one AX deadline during activation. Retry only while
    /// we still have a live window from the last scan, before dropping its handles.
    static func scan<T>(
        previouslyManaged: Bool, probe: () throws(AXTimeout) -> T
    ) throws(AXTimeout) -> T {
        do {
            return try probe()
        } catch {
            guard previouslyManaged, !Task.isCancelled else { throw error }

            return try probe()
        }
    }

    static func retainedWindows(
        in group: [CGWindowID], for pid: pid_t,
        previous: [CGWindowID: pid_t],
        visible: [CGWindowID: pid_t]
    ) -> [CGWindowID] {
        group.filter { previous[$0] == pid && visible[$0] == pid }
    }
}
