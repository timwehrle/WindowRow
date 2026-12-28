import ApplicationServices
import Dispatch
import os

/// Each app processes its own windows in strip order. A slow resize must not
/// delay the start of another app's moves in the same display frame.
struct FrameMove: Sendable {
    let id: CGWindowID
    let pid: pid_t
    let placement: WindowPlacement
    let write: @Sendable (inout WindowPlacement) -> AXError

    struct Result: Sendable {
        let placement: WindowPlacement
        let error: AXError
    }

    static func perform(_ moves: [FrameMove]) -> [CGWindowID: Result] {
        guard !moves.isEmpty, !Task.isCancelled else { return [:] }

        let batches = Array(Dictionary(grouping: moves, by: \.pid).values)
        let results = OSAllocatedUnfairLock(initialState: [CGWindowID: Result]())
        DispatchQueue.concurrentPerform(iterations: batches.count) { index in
            for move in batches[index] {
                guard !Task.isCancelled else { break }

                var placement = move.placement
                let error = move.write(&placement)
                let result = Result(placement: placement, error: error)
                results.withLock { $0[move.id] = result }

                if error == .cannotComplete { break }
            }
        }
        return results.withLock { $0 }
    }
}
