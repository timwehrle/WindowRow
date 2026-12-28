import ApplicationServices
import os
import QuartzCore

private let log = Logger(subsystem: "timwehrle.WindowRow", category: "WindowRenderer")

/// Owned by Desktop. Keep AX handles, estimated frames and per-process
/// recovery together so scans and display frames share the same write policy.
struct WindowRenderer {
    private var windows: [CGWindowID: AXUIElement] = [:]
    private(set) var placements: [CGWindowID: WindowPlacement] = [:]
    private(set) var owners: [CGWindowID: pid_t] = [:]
    var recovery = WindowRecovery()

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
        excluding: CGWindowID? = nil, animationFrame: Bool
    ) {
        var moves: [FrameMove] = []
        for (index, id) in strip.order.enumerated() where id != excluding {
            guard !Task.isCancelled else { return }
            guard let window = windows[id], let pid = owners[id], recovery.canMove(pid, now: CACurrentMediaTime()),
                  var placement = placements[id] else { continue }

            let left = strip.leftEdge(at: index, scrollOffset: offset) + (transition?.shift(at: index) ?? 0)
            var frame: CGRect = if let transition, transition.id == id {
                transition.frame(on: screen, offset: left)
            } else {
                screen.frame(offset: left, width: strip.width(of: id))
            }
            // Keep parking and offsets based on the accepted size. Placement
            // controls when to probe for a relaxed application constraint.
            if !animationFrame, transition?.id != id {
                frame.size.width = CGFloat(strip.requestedWidth(of: id))
            }
            guard frame != placement.frame else { continue }

            if animationFrame {
                // Only the transitioning window changes size between scans.
                if id != transition?.id {
                    guard frame.origin != placement.frame.origin else { continue }

                    frame.size = placement.frame.size
                }

                // AXUIElement is not Sendable. Each handle belongs to one move,
                // accessed under its lock while Desktop waits synchronously.
                let handle = OSAllocatedUnfairLock(uncheckedState: window)
                moves.append(FrameMove(id: id, pid: pid, placement: placement) { [frame] current in
                    handle.withLockUnchecked { window in
                        current.move(
                            to: frame, now: CACurrentMediaTime(),
                            setSize: window.setSize, setPosition: window.setPosition
                        )
                    }
                })
                continue
            }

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

        performMoves(moves, resizing: transition?.id)
    }

    private mutating func performMoves(_ moves: [FrameMove], resizing: CGWindowID?) {
        guard !moves.isEmpty else { return }

        let results = FrameMove.perform(moves)
        let stalled = Set(moves.filter { results[$0.id]?.error == .cannotComplete }.map(\.pid))
        for move in moves {
            guard let result = results[move.id] else { continue }

            // Even a failed resize can have successfully moved one edge.
            placements[move.id] = result.placement
            switch result.error {
            case .success:
                if !stalled.contains(move.pid) { recovery.moved(move.pid) }
            case .cannotComplete where move.id == resizing:
                recovery.deferUntilScan(move.pid, now: CACurrentMediaTime())
            case .cannotComplete:
                recovery.missedFrame(move.pid, now: CACurrentMediaTime())
            default:
                log.debug("Window \(move.id) move failed with AX error \(result.error.rawValue)")
            }
        }
    }

    mutating func timedOut(_ pid: pid_t) {
        recovery.timedOut(pid, now: CACurrentMediaTime())
        log.notice("Accessibility timeout for process \(pid), deferring until a later scan")
    }
}
