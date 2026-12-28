import AppKit

/// Overrides belong to a window, including while it is minimized or on another Space.
struct FloatingWindows {
    private struct Override {
        let owner: pid_t
        let rule: Settings.ApplicationRule?
        let floating: Bool
    }

    private var overrides: [CGWindowID: Override] = [:]

    mutating func tiledGroups(
        _ groups: [CGDirectDisplayID: [CGWindowID]],
        visible: WindowInventory,
        rules: [pid_t: Settings.ApplicationRule],
        toggle: CGWindowID?,
        placements: [CGWindowID: WindowPlacement]
    ) -> [CGDirectDisplayID: [CGWindowID]] {
        overrides = overrides.filter { visible.existing.contains($0.key) }

        return groups.mapValues { ids in
            ids.filter { id in
                guard let owner = visible.owners[id] else { return false }

                let rule = rules[owner]

                if let saved = overrides[id], saved.owner != owner || saved.rule != rule {
                    overrides[id] = nil
                }

                // Keep a learned constraint across Space changes, even when
                // the renderer has discarded the window's last placement.
                if overrides[id] == nil, rule == nil, placements[id]?.prefersFloating == true {
                    overrides[id] = Override(owner: owner, rule: nil, floating: true)
                }
                var floating = overrides[id]?.floating ?? (rule == .float)

                if id == toggle {
                    floating.toggle()
                    overrides[id] = Override(owner: owner, rule: rule, floating: floating)
                }
                return !floating
            }
        }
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
