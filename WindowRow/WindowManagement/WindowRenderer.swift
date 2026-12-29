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
    var recovery = WindowRecovery()
    private var scheduler = FrameScheduler()

    var busy: Bool { scheduler.busy }

    func isMoving(_ id: CGWindowID) -> Bool {
        guard let pid = owners[id] else { return false }

        return scheduler.target(id, pid: pid) != nil
    }

    func targetFrame(_ id: CGWindowID) -> CGRect? {
        guard let pid = owners[id] else { return nil }

        return scheduler.target(id, pid: pid) ?? placements[id]?.frame
    }

    mutating func prepareScan() -> Bool {
        scheduler.discardPending()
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

    mutating func submitFrames() {
        scheduler.submit(placements: placements)
    }

    mutating func observe(_ windows: [CGWindowID: AXUIElement], visible: WindowInventory) {
        self.windows = windows
        placements = placements.filter { visible.owners[$0.key] == owners[$0.key] && visible.bounds[$0.key] != nil }
        owners = visible.owners
        for id in windows.keys {
            guard let frame = visible.bounds[id] else { continue }

            if let expected = placements[id]?.frame, expected.size != frame.size {
                log.debug("Window \(id) size differs from last layout: \(frame.width) × \(frame.height)")
            }
            placements[id, default: WindowPlacement(frame: frame)].observe(frame)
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
        shifts: ColumnShifts? = nil, excluding: CGWindowID? = nil, animationFrame: Bool, applySizes: Bool = false
    ) {
        for (index, id) in strip.order.enumerated() where id != excluding {
            guard !Task.isCancelled else { return }
            guard let window = windows[id], let pid = owners[id], recovery.canMove(pid, now: CACurrentMediaTime()),
                  var placement = placements[id] else { continue }

            let left = strip.leftEdge(at: index, scrollOffset: offset)
                + (transition?.shift(at: index) ?? 0)
                + (shifts?.offset(for: id) ?? 0)
            var frame: CGRect = if let transition, transition.id == id {
                transition.frame(on: screen, offset: left)
            } else {
                screen.frame(offset: left, width: strip.width(of: id))
            }
            frame.origin.y += CGFloat(shifts?.verticalOffset(for: id) ?? 0)
            // Keep parking and offsets based on the accepted size. Placement
            // controls when to probe for a relaxed application constraint.
            if !animationFrame, transition?.id != id {
                frame.size.width = CGFloat(strip.requestedWidth(of: id))
            }

            if animationFrame {
                // A reversal can return to the committed frame while a newer
                // write is still running. Compare against the queued target.
                let latest = scheduler.target(id, pid: pid) ?? placement.frame

                if !applySizes, transition?.id != id { frame.size = latest.size }
                guard frame != latest else { continue }

                let handle = UncheckedAXElement(raw: window)
                scheduler.enqueue(FrameMove(id: id, pid: pid, frame: frame) { current, target in
                    let window = handle.raw
                    return current.move(
                        to: target, now: CACurrentMediaTime(),
                        setSize: { size in
                            // A relayout can take a full 30 Hz frame. Give size
                            // writes extra time without slowing position-only moves.
                            AXUIElementSetMessagingTimeout(window, 0.05)
                            defer { AXUIElementSetMessagingTimeout(window, 0.03) }
                            return window.setSize(size)
                        },
                        setPosition: window.setPosition
                    )
                })
                continue
            }
            guard frame != placement.frame else { continue }

            AXUIElementSetMessagingTimeout(window, 0.1)
            defer { AXUIElementSetMessagingTimeout(window, 0.03) }
            let result = placement.move(
                to: frame, now: CACurrentMediaTime(),
                setSize: window.setSize, setPosition: window.setPosition
            )
            placements[id] = placement

            if result == .cannotComplete {
                timedOut(pid)
            } else if result != .success {
                log.debug("Window \(id) move failed with AX error \(result.rawValue)")
            }
        }
    }

    mutating func timedOut(_ pid: pid_t) {
        recovery.timedOut(pid, now: CACurrentMediaTime())
        log.notice("Accessibility timeout for process \(pid), deferring until a later scan")
    }
}
