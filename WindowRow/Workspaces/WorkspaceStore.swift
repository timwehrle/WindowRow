import AppKit
import Observation

@MainActor
@Observable
final class WorkspaceStore {
    private(set) var groups: [Workspace]
    private(set) var active: Workspace?
    private(set) var stack: NSImage?
    private(set) var message: String?
    private let defaults: UserDefaults
    private var managed: [NSRunningApplication] = []
    private var hidden: Set<NSRunningApplication> = []
    @ObservationIgnored private var iconTransition: Task<Void, Never>?
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var row = IconRow(apps: [], focused: 0)
    @ObservationIgnored private var destination = IconRow(apps: [], focused: 0)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        groups =
            defaults.data(forKey: "workspaces").flatMap {
                try? JSONDecoder().decode([Workspace].self, from: $0)
            } ?? []
    }

    func save(_ group: Workspace) {
        guard let group = group.validated(among: groups) else { return }

        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group

            if active?.id == group.id {
                active = group
            }
        } else {
            groups.append(group)
        }
        persist()
    }

    func delete(_ group: Workspace) {
        if active?.id == group.id {
            select(nil)
        }
        groups.removeAll { $0.id == group.id }
        persist()
    }

    private func persist() {
        do {
            try defaults.set(JSONEncoder().encode(groups), forKey: "workspaces")
        } catch {
            message = "Couldn’t save workspaces."
        }
    }

    func refresh(_ pids: [pid_t], order: Desktop.AppOrder?) {
        if managed.map(\.processIdentifier) != pids {
            managed = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
        }
        hidden = hidden.filter { !$0.isTerminated }
        updateStack(order: order)
    }

    func didUnhide(_ app: NSRunningApplication) {
        // If the user hides this app again, All Apps should respect that choice.
        hidden.remove(app)
    }

    func select(_ group: Workspace?) {
        message = nil

        if let group {
            let members = group.apps.flatMap {
                NSRunningApplication.runningApplications(withBundleIdentifier: $0)
            }
            guard !members.isEmpty else {
                if active?.id == group.id {
                    select(nil)
                }
                message = "Open an app in \(group.name) first."
                return
            }

            for app in members {
                if app.isHidden {
                    app.unhide()
                }
                hidden.remove(app)
            }
            // Never hide apps the user already hid, or apps outside Window Row’s managed set.
            for app in managed where !app.isHidden && !members.contains(app) {
                // Visibility changes are asynchronous. A false return can still be
                // followed by a hide, so record the request and verify on restore.
                hidden.insert(app)
                app.hide()
            }
            members.first?.activate()
        } else {
            for app in hidden where !app.isTerminated && app.isHidden {
                app.unhide()
            }
            hidden.removeAll()
        }
        active = group
        updateStack(order: nil)
    }

    func updateStack(order: Desktop.AppOrder?) {
        if let order {
            let bundles = managed.reduce(into: [pid_t: String]()) { result, app in
                result[app.processIdentifier] = app.bundleIdentifier
            }
            let apps = order.pids.compactMap { bundles[$0] }

            if apps.count == order.pids.count {
                transition(to: IconRow(apps: apps, focused: order.index))
                return
            }
        }

        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let apps = active?.orderedApps(frontmost: front) ?? managed.compactMap(\.bundleIdentifier)
        transition(to: IconRow(apps: apps, focused: 0))
    }

    private func transition(to next: IconRow) {
        guard next != destination else { return }

        destination = next
        iconTransition?.cancel()
        iconTransition = nil
        for id in next.positions.keys where icons[id] == nil {
            if let icon = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon {
                icons[id] = icon
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                icons[id] = NSWorkspace.shared.icon(forFile: url.path)
            }
        }

        guard !row.positions.isEmpty, !next.positions.isEmpty,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            draw(next)
            return
        }

        let current = row
        iconTransition = Task { [weak self] in
            let start = CACurrentMediaTime()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(16))
                } catch { return }
                guard let self, !Task.isCancelled else { return }

                let progress = min(1, (CACurrentMediaTime() - start) / 0.18)
                draw(current.sliding(to: next, progress: 1 - pow(1 - progress, 3)))

                if progress >= 1 {
                    iconTransition = nil
                    return
                }
            }
        }
    }

    private func draw(_ frame: IconRow) {
        row = frame

        if frame == destination {
            icons = icons.filter { frame.positions[$0.key] != nil }
        }
        let items = frame.positions.compactMap { id, position in
            icons[id].map { (icon: $0, position: position) }
        }.sorted { abs($0.position) > abs($1.position) }
        guard !items.isEmpty else {
            stack = nil
            return
        }

        // MenuBarExtra accepts one image. Keep its width stable as icons move
        // through the center, drawing the nearest icon last.
        stack = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { _ in
            for (icon, position) in items {
                let distance = abs(position)
                let size = 20 - 4 * min(1, distance)
                let x = 20 + 12 * position - size / 2
                let rect = CGRect(x: x, y: (20 - size) / 2, width: size, height: size)
                icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: min(1, 2 - distance))
            }
            return true
        }
    }
}
