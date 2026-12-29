import ApplicationServices
import Foundation
import QuartzCore

enum ScanReason: Equatable, Sendable {
    case poll
    case focusChanged
    case windowsChanged
    case toggleFloating
    case spaceChanged

    var isSwitching: Bool { self == .spaceChanged }
    var isPoll: Bool { self == .poll }
    var isInterruptible: Bool { self != .spaceChanged && self != .toggleFloating }

    private var priority: Int {
        switch self {
        case .poll: 0
        case .focusChanged: 1
        case .windowsChanged: 2
        case .toggleFloating: 3
        case .spaceChanged: 4
        }
    }

    func merged(with next: Self) -> Self {
        next.priority >= priority ? next : self
    }
}

struct RecheckBackoff: Equatable, Sendable {
    private struct Context: Equatable, Sendable {
        let frontmost: pid_t?
        let owners: [CGWindowID: pid_t]
    }

    private(set) var nextAttemptAt: TimeInterval = .infinity
    private(set) var attempts = 0
    private var context: Context?

    func isPending(at now: TimeInterval) -> Bool {
        now >= nextAttemptAt
    }

    mutating func update(
        needsRecheck: Bool,
        frontmost: pid_t?,
        visible: [CGWindowID: pid_t],
        now: TimeInterval = CACurrentMediaTime()
    ) {
        guard needsRecheck else {
            attempts = 0
            context = nil
            nextAttemptAt = .infinity
            return
        }

        let nextContext = Context(frontmost: frontmost, owners: visible)

        if nextContext != context {
            context = nextContext
            attempts = 0
            nextAttemptAt = now + 1
            return
        }

        // Only consume a retry attempt once the scheduled deadline has been reached.
        guard now >= nextAttemptAt else { return }

        attempts += 1
        guard attempts < 3 else {
            nextAttemptAt = .infinity
            return
        }

        nextAttemptAt = now + TimeInterval(1 << attempts)
    }
}

extension Desktop {
    enum ScanResult {
        case missionControl
        case retry(SpaceScan?)
        case ready(Snapshot)
    }

    struct Snapshot {
        let presentation: StripPresentation
        let motion: CGDirectDisplayID?
        let target: FocusTarget?
        let ring: FocusRing?
    }

    struct ScanRequest: Sendable {
        let screens: [CGDirectDisplayID: DisplayArea]
        let frontmost: pid_t?
        let fallback: CGDirectDisplayID
        let reason: ScanReason
        let settings: Settings
        let drag: Drag?
        let scrolled: CGDirectDisplayID?
        let animated: Bool
    }

    func validate(
        _ scan: Scan, spaces currentSpaces: DisplaySpaces, frames: [CGWindowID: CGRect],
        request: ScanRequest, previous: SpaceScan?
    ) -> ScanResult? {
        let displays = Array(request.screens.keys)
        // A Space may change while AX is waiting on another process.
        guard currentSpaces == DisplaySpaces.current(for: displays) else { return .retry(nil) }

        let sample = SpaceScan(
            displays: displays, spaces: currentSpaces, groups: scan.groups,
            frames: frames, screens: request.screens, frontmost: request.frontmost,
            focus: scan.focus.window(), previous: previous
        )

        if sample.needsConfirmation(
            committed: spaces, strips: strips, switching: request.reason.isSwitching,
            stillAssigned: { id, display in
                !scan.minimized.contains(id) && currentSpaces.isDefinitelyOnActiveSpace(id, on: display)
            }
        ) {
            return .retry(sample)
        }

        return nil
    }

    struct Scan {
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var minimized: Set<CGWindowID> = []
        var focus = FocusSample.unavailable

        /// AX may recover without another notification or a change in window bounds.
        func needsRecheck(
            frontmost: pid_t?, visible: [CGWindowID: pid_t], eligible: [CGWindowID: pid_t]
        ) -> Bool {
            if let frontmost, visible.values.contains(frontmost),
               focus.window().flatMap({ visible[$0] }) != frontmost
            {
                return true
            }
            return eligible.contains { id, pid in
                visible[id] == pid && windows[id] == nil && !minimized.contains(id)
            }
        }
    }

    func scanWindows(
        _ visible: WindowInventory,
        request: ScanRequest,
        spaces: DisplaySpaces,
        now: TimeInterval
    ) -> Scan {
        let screens = request.screens
        var scan = Scan()
        for pid in visible.processes {
            guard !Task.isCancelled else { break }

            if renderer.recovery.canScan(pid, now: now) {
                do {
                    if try scanApplication(
                        pid, visible, request: request, spaces: spaces, into: &scan
                    ) {
                        continue
                    }
                } catch {
                    renderer.timedOut(pid)
                }
            }

            // Preserve slots, never AX handles. A closed or hidden window must
            // disappear even while its owner is unresponsive.
            for display in screens.keys {
                let key = spaces.key(for: display)
                let pending = WindowRecovery.retainedWindows(
                    in: strips[key]?.order ?? [], for: pid, previous: renderer.owners, visible: visible.owners
                ).filter { spaces.belongsToActiveSpace($0, on: display) }
                guard !pending.isEmpty else { continue }

                scan.groups[display, default: []].append(contentsOf: pending)
            }
        }
        return scan
    }

    private func scanApplication(
        _ pid: pid_t,
        _ visible: WindowInventory,
        request: ScanRequest,
        spaces: DisplaySpaces,
        into scan: inout Scan
    ) throws(AXTimeout) -> Bool {
        let screens = request.screens
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { return false }

        if pid == request.frontmost {
            try scan.focus.read { () throws(AXTimeout) in
                try app.element(kAXFocusedWindowAttribute)?.windowID()
            }
        }

        // Commit the process together so a timeout halfway through cannot
        // duplicate columns when we fall back to the last scan.
        var found: [(CGWindowID, CGDirectDisplayID, AXUIElement)] = []
        for window in items {
            guard !Task.isCancelled else { return false }
            guard let id = try window.windowID() else { continue }

            // Off-Space windows only matter if an active strip is waiting for them.
            guard visible.owners[id] == pid || screens.keys.contains(where: {
                strips[spaces.key(for: $0)]?.order.contains(id) == true
            }) else { continue }

            if try window.attribute(kAXMinimizedAttribute) as? Bool == true {
                scan.minimized.insert(id)
                continue
            }
            let cached = eligibleWindows[id] == pid
            guard let (id, display) = try window.tileLocation(
                      id: id, bounds: visible.bounds, screens: screens, skipStaticChecks: cached
                  ),
                  visible.owners[id] == pid,
                  spaces.belongsToActiveSpace(id, on: display) else { continue }

            AXUIElementSetMessagingTimeout(window, 0.03)
            found.append((id, display, window))
        }

        for (id, display, window) in found {
            scan.windows[id] = window
            scan.groups[display, default: []].append(id)
        }
        return true
    }
}
