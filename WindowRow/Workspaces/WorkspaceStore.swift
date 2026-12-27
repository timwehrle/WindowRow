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
    private var iconIDs: [String] = []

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

    func refresh(_ pids: [pid_t]) {
        if managed.map(\.processIdentifier) != pids {
            managed = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
        }
        hidden = hidden.filter { !$0.isTerminated }
        updateStack()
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
        updateStack()
    }

    private func updateStack() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var seen = Set<String>()
        let apps = active?.orderedApps(frontmost: front) ?? managed.compactMap(\.bundleIdentifier)
        let ids = Array(apps.filter { seen.insert($0).inserted }.prefix(3))
        guard ids != iconIDs else { return }

        iconIDs = ids
        let icons = ids.compactMap { id -> NSImage? in
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
               let icon = app.icon
            {
                return icon
            }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                return nil
            }

            return NSWorkspace.shared.icon(forFile: url.path)
        }
        stack = Self.iconStack(icons)
    }

    static func iconStack(_ icons: [NSImage]) -> NSImage? {
        guard !icons.isEmpty else { return nil }

        let size = NSSize(width: 20 + 6 * (icons.count - 1), height: 20)
        return NSImage(size: size, flipped: false) { _ in
            for (index, icon) in icons.enumerated().reversed() {
                let inset = CGFloat(index)
                let frame = CGRect(x: inset * 7, y: inset, width: 20 - 2 * inset, height: 20 - 2 * inset)
                icon.draw(in: frame)
            }
            return true
        }
    }
}
