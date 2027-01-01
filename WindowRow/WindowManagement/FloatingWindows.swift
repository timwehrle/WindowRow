import AppKit

/// Manual overrides persist across Spaces. Learned resize constraints also
/// survive Space switches, but clear if the viewport or observed size disproves them.
struct FloatingWindows {
    struct Override: Codable, Equatable {
        let owner: pid_t
        let rule: Settings.ApplicationRule?
        let floating: Bool
    }

    private struct Learned {
        let owner: pid_t
        let viewportHeight: CGFloat?
        let kind: WindowPlacement.FloatingConstraint
    }

    private(set) var overrides: [CGWindowID: Override] = [:]
    private var learned: [CGWindowID: Learned] = [:]

    mutating func restore(_ saved: [CGWindowID: Override]) {
        overrides = saved
    }

    mutating func tiledGroups(
        _ groups: [CGDirectDisplayID: [CGWindowID]],
        visible: WindowInventory,
        rules: [pid_t: Settings.ApplicationRule],
        toggle: CGWindowID?,
        placements: [CGWindowID: WindowPlacement],
        screens: [CGDirectDisplayID: DisplayArea] = [:],
        learnConstraints: Bool = true
    ) -> [CGDirectDisplayID: [CGWindowID]] {
        overrides = overrides.filter { visible.existing.contains($0.key) }
        learned = learned.filter { visible.existing.contains($0.key) }

        return Dictionary(uniqueKeysWithValues: groups.map { display, ids in
            let viewport = screens[display]?.viewport
            let tiled = ids.filter { id in
                guard let owner = visible.owners[id] else { return false }

                let rule = rules[owner]

                if let saved = overrides[id], saved.owner != owner || saved.rule != rule {
                    overrides[id] = nil
                }

                if let saved = learned[id],
                   saved.owner != owner || rule != nil
                   || saved.viewportHeight.map({ height in
                       viewport.map { abs(height - $0.height) > 1 } ?? false
                   }) == true
                   || placements[id]?.contradicts(saved.kind, in: viewport) == true
                {
                    learned[id] = nil
                }

                if learnConstraints, overrides[id] == nil, rule == nil, learned[id] == nil,
                   let kind = placements[id]?.floatingConstraint(in: viewport)
                {
                    learned[id] = Learned(owner: owner, viewportHeight: viewport?.height, kind: kind)
                }

                var floating = overrides[id]?.floating ?? rule.map { $0 == .float } ?? (learned[id] != nil)

                if id == toggle {
                    floating.toggle()
                    learned[id] = nil
                    overrides[id] = Override(
                        owner: owner, rule: rule, floating: floating
                    )
                }
                return !floating
            }
            return (display, tiled)
        })
    }
}

private extension WindowPlacement {
    func floatingConstraint(in viewport: CGRect?) -> FloatingConstraint? {
        // A parked window can have only one point visible at the display edge.
        if let viewport, frame.intersection(viewport).width <= 1 { return nil }

        return floatingConstraint(forHeight: viewport?.height)
    }

    func contradicts(_ constraint: FloatingConstraint, in viewport: CGRect?) -> Bool {
        switch constraint {
        case .fixedHeight:
            guard let viewport else { return false }

            return abs(frame.height - viewport.height) <= max(32, viewport.height * 0.05)
        case let .proportional(ratio):
            guard frame.height > 0 else { return false }

            return abs(frame.width - frame.height * ratio) > max(8, frame.width * 0.05)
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
