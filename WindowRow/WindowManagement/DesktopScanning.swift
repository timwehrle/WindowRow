import ApplicationServices
import Foundation

extension Desktop {
    struct Scan {
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var minimized: Set<CGWindowID> = []
        var focus = FocusSample.unavailable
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
