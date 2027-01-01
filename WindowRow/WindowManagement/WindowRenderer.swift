import ApplicationServices
import os
import QuartzCore

private let log = Logger(subsystem: "timwehrle.WindowRow", category: "WindowRenderer")

/// Each AX handle is confined to its process batch. A scan drains active
/// batches before replacing or reusing handles.
private struct UncheckedAXElement: @unchecked Sendable {
    let raw: AXUIElement
}

/// Owned by Desktop. Keep AX handles, estimated frames and per-process
/// recovery together so scans and display frames share the same write policy.
struct WindowRenderer {
    private var windows: [CGWindowID: AXUIElement] = [:]
    private(set) var placements: [CGWindowID: WindowPlacement] = [:]
    private(set) var owners: [CGWindowID: pid_t] = [:]
    var enhancedApplications: Set<pid_t> = []
    var recovery = WindowRecovery()
    private var scheduler = FrameScheduler()

    var pendingWrites: DispatchGroup? { scheduler.pendingWrites }
    var busy: Bool { scheduler.busy }

    func isMoving(_ id: CGWindowID) -> Bool {
        guard let pid = owners[id] else { return false }

        return scheduler.target(id, pid: pid) != nil
    }

    func targetFrame(_ id: CGWindowID) -> CGRect? {
        guard let pid = owners[id] else { return nil }

        return scheduler.target(id, pid: pid) ?? placements[id]?.frame
    }

    mutating func finishMotion(cancelled: Bool) -> DispatchGroup? {
        if cancelled { scheduler.discardPending() } else { scheduler.finishMotion() }
        return scheduler.restorationGroup
    }

    mutating func prepareScan() -> Bool {
        collectFrames()
        return !busy
    }

    func waitingForResize(_ id: CGWindowID, now: TimeInterval) -> Bool {
        guard let pid = owners[id], !recovery.isWaiting(pid) else { return false }

        return scheduler.target(id, pid: pid) != nil || !recovery.canMove(pid, now: now)
    }

    mutating func collectFrames() {
        for batch in scheduler.collect() {
            apply(batch, now: CACurrentMediaTime())
        }
    }

    mutating func apply(_ batch: [FrameMove.Result], now: TimeInterval) {
        for result in batch {
            placements[result.id] = result.placement

            if result.error != .success, result.error != .cannotComplete {
                log.debug("Window \(result.id) move failed with AX error \(result.error.rawValue)")
            }
        }
        guard let last = batch.last else { return }

        if last.error == .cannotComplete {
            performance.emitEvent("Missed AX frame", "pid \(last.pid)")
            recovery.missedFrame(last.pid, now: now)
        } else if batch.allSatisfy({ $0.error == .success }) {
            recovery.moved(last.pid)
        }
    }

    mutating func submitFrames(wake: @escaping @Sendable () -> Void) {
        scheduler.submit(placements: placements, enhancedApplications: enhancedApplications, wake: wake)
    }

    var nextSettlement: TimeInterval? {
        windows.keys.compactMap { placements[$0]?.settlingUntil }.min()
    }

    mutating func observe(
        _ windows: [CGWindowID: AXUIElement], visible: WindowInventory, newlyCreated: Set<CGWindowID> = []
    ) {
        let now = CACurrentMediaTime()
        self.windows = windows
        // Retain placements for off-Space windows while they still exist so
        // Space switches don't wipe learned width limits or corner radii.
        placements = placements.filter { id, _ in
            guard visible.existing.contains(id) || visible.bounds[id] != nil else { return false }

            if let currentOwner = visible.owners[id], let previousOwner = owners[id], currentOwner != previousOwner {
                return false
            }
            return true
        }
        owners = visible.owners
        for id in windows.keys {
            guard let frame = visible.bounds[id] else { continue }

            if let expected = placements[id]?.frame, expected.size != frame.size {
                log.debug("Window \(id) size differs from last layout: \(frame.width) × \(frame.height)")
            }
            let start = newlyCreated.contains(id) ? now : nil
            placements[id, default: WindowPlacement(frame: frame, settlingFrom: start)].observe(frame, now: now)
        }
    }

    mutating func confirmResize(_ id: CGWindowID, readFrame: () -> CGRect?) {
        placements[id]?.confirmResize(readFrame: readFrame)

        if #available(macOS 26, *), placements[id]?.cornerRadius == nil {
            let radius = windowCornerRadius(id)
            placements[id]?.cornerRadius = radius >= 0 ? radius : FocusRing.fallbackRadius
        }
    }

    func canActivate(_ id: CGWindowID) -> Bool {
        guard let pid = owners[id] else { return false }

        return windows[id] != nil && !recovery.isWaiting(pid)
    }

    mutating func render(
        _ strip: Strip, on screen: DisplayArea, offset: Int, transition: ResizeTransition?,
        shifts: ColumnShifts? = nil, excluding: CGWindowID? = nil, animationFrame: Bool, applySizes: Bool = false,
        verifyPosition: Bool = false
    ) {
        let resizing = transition.flatMap { placements[$0.id] }
        for (index, id) in strip.order.enumerated() where id != excluding {
            guard !Task.isCancelled else { return }
            guard let window = windows[id], let pid = owners[id], recovery.canMove(pid, now: CACurrentMediaTime()),
                  let placement = placements[id] else { continue }

            let left = strip.leftEdge(at: index, scrollOffset: offset)
                + (transition?.shift(at: index) { resizing?.spacingWidth(for: $0) ?? $0 } ?? 0)
                + (shifts?.offset(for: id) ?? 0)
            var frame: CGRect = if let transition, transition.id == id {
                transition.frame(on: screen, offset: left)
            } else {
                screen.frame(offset: left, width: strip.width(of: id))
            }
            frame.origin.y += CGFloat(shifts?.verticalOffset(for: id) ?? 0)
            let latest = scheduler.target(id, pid: pid) ?? placement.frame
            let isParked = frame.intersection(screen.viewport).width <= 1
            let resolvedSize = placement.resolvedSize(frame.size)
            let needsInitialSize = !isParked && placement.needsInitialSize(for: resolvedSize, current: latest.size)
            let positionOnly = isParked || (animationFrame && !applySizes && transition?.id != id && !needsInitialSize)

            if positionOnly { frame.size = latest.size }
            guard frame != latest else { continue }

            if latest == placement.frame, frame.origin == latest.origin,
               resolvedSize == latest.size { continue }

            let verify = (verifyPosition || !animationFrame) && !isParked
            let handle = UncheckedAXElement(raw: window)
            let final = transition?.id != id || transition?.moving == false
            scheduler.enqueue(FrameMove(id: id, pid: pid, frame: frame) { current, target in
                let window = handle.raw

                if positionOnly {
                    return current.movePosition(
                        to: target.origin, verify: verify,
                        setPosition: window.setPosition, readPosition: window.currentPosition
                    )
                }
                AXUIElementSetMessagingTimeout(window, animationFrame ? 0.05 : 0.1)
                defer { AXUIElementSetMessagingTimeout(window, 0.03) }
                var resized = false
                let error = current.move(
                    to: target, now: CACurrentMediaTime(),
                    setSize: { size in
                        let result = window.setSize(size)
                        resized = result == .success
                        return result
                    },
                    setPosition: window.setPosition,
                    readSize: window.currentSize
                )

                if resized, error == .success, let size = window.currentSize() {
                    current.readBackSize(size, final: final)
                }

                // Resizing can move the origin, even after a successful pre-move.
                if verifyPosition || resized, !isParked, error == .success {
                    return current.verifyOrigin(
                        target.origin, setPosition: window.setPosition, readPosition: window.currentPosition
                    )
                }
                return error
            })
        }
    }

    mutating func observeDrag(_ id: CGWindowID, frame: CGRect) {
        placements[id]?.observe(frame)
    }

    func managedProcesses(visible: [CGWindowID: pid_t]) -> Set<pid_t> {
        Set(windows.keys.compactMap { id in
            guard let pid = owners[id], visible[id] == pid else { return nil }

            return pid
        })
    }

    mutating func timedOut(_ pid: pid_t) {
        recovery.timedOut(pid, now: CACurrentMediaTime())
        log.notice("Accessibility timeout for process \(pid), deferring until a later scan")
    }
}

extension Desktop {
    func submitFrames() {
        renderer.submitFrames { [weak self] in
            Task { await self?.resumePendingFrames() }
        }
    }

    private func resumePendingFrames() {
        renderer.collectFrames()
        submitFrames()
    }

    func finishMotion(cancelled: Bool) async {
        guard let group = renderer.finishMotion(cancelled: cancelled) else { return }

        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
    }
}
