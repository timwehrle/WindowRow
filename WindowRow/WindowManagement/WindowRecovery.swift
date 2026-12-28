import CoreGraphics
import Foundation

struct WindowRecovery {
    private var retryAfter: [pid_t: TimeInterval] = [:]

    private var frameRetry: [pid_t: TimeInterval] = [:]

    var hasPending: Bool { !retryAfter.isEmpty || !frameRetry.isEmpty }

    func canMove(_ pid: pid_t, now: TimeInterval) -> Bool {
        !isWaiting(pid) && now >= (frameRetry[pid] ?? now)
    }

    mutating func missedFrame(_ pid: pid_t, now: TimeInterval) {
        if frameRetry[pid] == nil {
            frameRetry[pid] = now + 0.016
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

    static func retainedWindows(
        in group: [CGWindowID], for pid: pid_t,
        previous: [CGWindowID: pid_t],
        visible: [CGWindowID: pid_t]
    ) -> [CGWindowID] {
        group.filter { previous[$0] == pid && visible[$0] == pid }
    }
}
