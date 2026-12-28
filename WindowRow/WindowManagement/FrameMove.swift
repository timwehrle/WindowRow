import ApplicationServices
import Dispatch
import os

let performance = OSSignposter(subsystem: "timwehrle.WindowRow", category: "Performance")

struct FrameMove: Sendable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
    let write: @Sendable (inout WindowPlacement, CGRect) -> AXError

    struct Result: Sendable {
        let id: CGWindowID
        let pid: pid_t
        let placement: WindowPlacement
        let error: AXError
    }
}

/// Desktop owns the queue. Workers receive only immutable batches, and publish
/// results together so the next batch starts with the latest placement.
struct FrameScheduler {
    private var pending: [pid_t: [FrameMove]] = [:]
    private var active: [pid_t: [FrameMove]] = [:]
    private struct Mailbox {
        var generation = 0
        var results: [pid_t: [FrameMove.Result]] = [:]
    }

    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    var busy: Bool { !active.isEmpty || !pending.isEmpty }

    func target(_ id: CGWindowID, pid: pid_t) -> CGRect? {
        pending[pid]?.first { $0.id == id }?.frame ?? active[pid]?.first { $0.id == id }?.frame
    }

    mutating func enqueue(_ move: FrameMove) {
        if let index = pending[move.pid]?.firstIndex(where: { $0.id == move.id }) {
            pending[move.pid]?[index] = move
        } else {
            pending[move.pid, default: []].append(move)
        }
    }

    mutating func discardPending() {
        pending.removeAll()
        // AX calls already in progress must finish, but no subsequent window
        // in that batch should be moved after a Space or desktop change.
        mailbox.withLock { $0.generation += 1 }
    }

    mutating func submit(placements: [CGWindowID: WindowPlacement]) {
        guard !pending.isEmpty, !Task.isCancelled else { return }

        let generation = mailbox.withLock { $0.generation }
        for pid in pending.keys where active[pid] == nil {
            guard let moves = pending.removeValue(forKey: pid) else { continue }

            let batch = moves.compactMap { move in
                placements[move.id].map { (move, $0) }
            }
            guard !batch.isEmpty else { continue }

            active[pid] = moves
            DispatchQueue.global(qos: .userInteractive).async { [mailbox] in
                var results: [FrameMove.Result] = []
                for (move, start) in batch {
                    guard mailbox.withLock({ $0.generation == generation }) else { break }

                    var placement = start
                    let interval = performance.beginInterval("AX write", id: performance.makeSignpostID(), "pid \(pid)")
                    let error = move.write(&placement, move.frame)
                    performance.endInterval("AX write", interval)
                    results.append(FrameMove.Result(
                        id: move.id, pid: pid, placement: placement, error: error
                    ))

                    if error == .cannotComplete { break }
                }
                let finished = results
                mailbox.withLock { $0.results[pid] = finished }
            }
        }
    }

    mutating func collect() -> [[FrameMove.Result]] {
        guard !active.isEmpty else { return [] }

        let batches = mailbox.withLock { state in
            defer { state.results.removeAll() }
            return state.results
        }
        for (pid, batch) in batches {
            active[pid] = nil

            if batch.last?.error == .cannotComplete { pending[pid] = nil }
        }
        return Array(batches.values)
    }
}
