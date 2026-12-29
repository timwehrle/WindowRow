import AppKit

/// Overrides belong to a window, including while it is minimized or on another Space.
struct FloatingWindows {
    private struct Override {
        let owner: pid_t
        let rule: Settings.ApplicationRule?
        let floating: Bool
        let automaticViewportHeight: CGFloat?
    }

    private var overrides: [CGWindowID: Override] = [:]

    mutating func tiledGroups(
        _ groups: [CGDirectDisplayID: [CGWindowID]],
        visible: WindowInventory,
        rules: [pid_t: Settings.ApplicationRule],
        toggle: CGWindowID?,
        placements: [CGWindowID: WindowPlacement],
        screens: [CGDirectDisplayID: DisplayArea] = [:]
    ) -> [CGDirectDisplayID: [CGWindowID]] {
        overrides = overrides.filter { visible.existing.contains($0.key) }

        return Dictionary(uniqueKeysWithValues: groups.map { display, ids in
            let viewport = screens[display]?.viewport
            let tiled = ids.filter { id in
                guard let owner = visible.owners[id] else { return false }

                let rule = rules[owner]

                if let saved = overrides[id],
                   saved.owner != owner || saved.rule != rule
                   || (saved.automaticViewportHeight.map { height in
                       viewport.map { abs(height - $0.height) > 1 } ?? false
                   } ?? false)
                {
                    overrides[id] = nil
                }

                // Keep a learned constraint across Space changes, even when
                // the renderer has discarded the window's last placement.
                // Never auto-float a window parked outside the viewport.
                let onScreen = viewport.map { area in
                    guard let frame = placements[id]?.frame else { return true }

                    let overlap = frame.intersection(area)
                    return !overlap.isNull && overlap.width > 1
                } ?? true

                if overrides[id] == nil, rule == nil, onScreen,
                   placements[id]?.prefersFloating(forHeight: viewport?.height) == true
                {
                    overrides[id] = Override(
                        owner: owner, rule: nil, floating: true,
                        automaticViewportHeight: viewport?.height
                    )
                }
                var floating = overrides[id]?.floating ?? (rule == .float)

                if id == toggle {
                    floating.toggle()
                    overrides[id] = Override(
                        owner: owner, rule: rule, floating: floating, automaticViewportHeight: nil
                    )
                }
                return !floating
            }
            return (display, tiled)
        })
    }
}

extension WindowInventory {
    func applicationRules(_ rules: [String: Settings.ApplicationRule]) -> [pid_t: Settings.ApplicationRule] {
        guard !rules.isEmpty else { return [:] }

        var result: [pid_t: Settings.ApplicationRule] = [:]
        for pid in processes {
            if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                result[pid] = rules[bundle]
            }
        }
        return result
    }
}
