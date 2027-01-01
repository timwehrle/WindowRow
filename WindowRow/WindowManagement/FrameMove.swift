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

/// Only this PID's serial queue touches the restoration closure and its AX handle.
/// Ending a gesture schedules restoration behind any in-flight write and ahead
/// of the next gesture, even if the application has stopped responding.
private final class EnhancedInterfaceSession: @unchecked Sendable {
    let queue = DispatchQueue(label: "Window Row enhanced AX writes", qos: .userInteractive)
    private var restore: (() -> Void)?

    func begin(_ pid: pid_t, suspend: FrameScheduler.Suspend) {
        dispatchPrecondition(condition: .onQueue(queue))

        if restore == nil { restore = suspend(pid) ?? {} }
    }

    func finish() {
        dispatchPrecondition(condition: .onQueue(queue))
        restore?()
        restore = nil
    }
}

/// Desktop owns the queue. Workers receive only immutable batches, and publish
/// results together so the next batch starts with the latest placement.
struct FrameScheduler {
    typealias Suspend = @Sendable (pid_t) -> (() -> Void)?
    private let suspend: Suspend
    private var sessions: [pid_t: EnhancedInterfaceSession] = [:]
    private var participating: Set<pid_t> = []
    private let restores = DispatchGroup()
    private let writes = DispatchGroup()

    var pendingWrites: DispatchGroup? {
        writes.wait(timeout: .now()) == .success ? nil : writes
    }

    init(suspend: @escaping Suspend = suspendEnhancedInterface) {
        self.suspend = suspend
    }

    mutating func finishMotion() {
        for pid in participating {
            guard let session = sessions[pid] else { continue }

            session.queue.async(group: restores) { session.finish() }
        }
        participating.removeAll()
    }

    var restorationGroup: DispatchGroup? {
        restores.wait(timeout: .now()) == .success ? nil : restores
    }

    private mutating func session(for pid: pid_t, enhanced: Bool) -> EnhancedInterfaceSession? {
        guard enhanced else { return nil }

        participating.insert(pid)

        if let existing = sessions[pid] { return existing }

        let session = EnhancedInterfaceSession()
        sessions[pid] = session
        return session
    }

    private var pending: [pid_t: [FrameMove]] = [:]
    private var active: [pid_t: [FrameMove]] = [:]
    private struct Mailbox {
        var generation = 0
        var wake: [pid_t: @Sendable () -> Void] = [:]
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
        mailbox.withLock { state in
            state.generation += 1
            state.wake.removeAll()
        }
        finishMotion()

        if restorationGroup == nil { sessions.removeAll() }
    }

    mutating func submit(
        placements: [CGWindowID: WindowPlacement],
        enhancedApplications: Set<pid_t> = [],
        wake: (@Sendable () -> Void)? = nil
    ) {
        guard !pending.isEmpty, !Task.isCancelled else { return }

        let generation = mailbox.withLock { $0.generation }
        for pid in pending.keys {
            if active[pid] != nil {
                let ready = mailbox.withLock { state in
                    if state.results[pid] != nil { return true }

                    state.wake[pid] = wake
                    return false
                }

                if ready { wake?() }
                continue
            }
            guard let moves = pending.removeValue(forKey: pid) else { continue }

            let batch = moves.compactMap { move in
                placements[move.id].map { (move, $0) }
            }
            guard !batch.isEmpty else { continue }

            active[pid] = moves
            let session = session(for: pid, enhanced: enhancedApplications.contains(pid))
            let queue = session?.queue ?? DispatchQueue.global(qos: .userInteractive)
            queue.async(group: writes) { [mailbox, suspend] in
                guard mailbox.withLock({ $0.generation == generation }) else {
                    mailbox.withLock { $0.results[pid] = [] }
                    return
                }

                session?.begin(pid, suspend: suspend)
                var results: [FrameMove.Result] = []
                for (move, start) in batch {
                    guard mailbox.withLock({ $0.generation == generation }) else { break }

                    var placement = start
                    let interval = performance.beginInterval(
                        "AX write",
                        id: performance.makeSignpostID(),
                        "pid \(pid) window \(move.id)"
                    )
                    let error = move.write(&placement, move.frame)
                    performance.endInterval("AX write", interval)
                    results.append(FrameMove.Result(
                        id: move.id, pid: pid, placement: placement, error: error
                    ))

                    if error == .cannotComplete { break }
                }

                if results.last?.error == .cannotComplete { session?.finish() }
                let finished = results
                let notify = mailbox.withLock { state in
                    state.results[pid] = finished
                    return state.wake.removeValue(forKey: pid)
                }
                notify?()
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
