import ApplicationServices
import Dispatch
import os

/// One position update in a display frame. The desktop actor waits for all
/// writes before committing their results or accepting the next frame.
struct FrameMove: Sendable {
    let id: CGWindowID
    let pid: pid_t
    let point: CGPoint
    let write: @Sendable (CGPoint) -> AXError

    static func perform(_ moves: [FrameMove]) -> [CGWindowID: AXError] {
        guard !moves.isEmpty else { return [:] }

        var pending = moves
        let results = OSAllocatedUnfairLock(initialState: [CGWindowID: AXError]())
        while !pending.isEmpty, !Task.isCancelled {
            // At most one request per process per round. Keep each app's
            // windows in strip order and check cancellation between rounds.
            var busy = Set<pid_t>()
            let round = pending.filter { busy.insert($0.pid).inserted }
            DispatchQueue.concurrentPerform(iterations: round.count) { index in
                let move = round[index]
                let result = move.write(move.point)
                results.withLock { $0[move.id] = result }
            }
            let finished = results.withLock { $0 }
            let stalled = Set(round.filter { finished[$0.id] == .cannotComplete }.map(\.pid))
            pending.removeAll { finished[$0.id] != nil || stalled.contains($0.pid) }
        }
        return results.withLock { $0 }
    }
}
