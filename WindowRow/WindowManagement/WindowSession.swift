import AppKit
import os

private let sessionLog = Logger(subsystem: "timwehrle.WindowRow", category: "Session")

/// Only the same running application can reclaim a window. Window numbers and PIDs
/// alone can both be reused. No document paths or window titles are recorded.
struct WindowOwner: Codable, Equatable, Hashable {
    let pid: pid_t
    let bundle: String?
    let launched: Date?

    static func current(_ pid: pid_t) -> Self? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }

        return Self(pid: pid, bundle: app.bundleIdentifier, launched: app.launchDate)
    }

    func matches(_ live: Self?) -> Bool {
        launched != nil && self == live
    }
}

struct OriginalWindow: Codable, Equatable {
    let owner: WindowOwner
    let display: CGDirectDisplayID
    let bounds: CGRect
    let frame: CGRect
}

struct SavedLayout: Codable, Equatable {
    let owners: [CGWindowID: WindowOwner]
    let rows: [SpaceKey: Strip.Snapshot]
    let overrides: [CGWindowID: FloatingWindows.Override]
}

/// All file operations are serialized by Desktop, away from the main actor.
struct SessionFiles {
    var directory = URL.applicationSupportDirectory.appending(path: "WindowRow", directoryHint: .isDirectory)

    enum File: String { case layout, recovery }

    private func url(_ file: File) -> URL {
        directory.appending(path: file.rawValue + ".json")
    }

    func read<Value: Decodable>(_ file: File, as type: Value.Type) -> Value? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url(file)))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            sessionLog.error("Could not read \(file.rawValue): \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    func write(_ value: some Encodable, to file: File) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONEncoder().encode(value).write(to: url(file), options: .atomic)
            return true
        } catch {
            sessionLog.error("Could not save \(file.rawValue): \(error.localizedDescription)")
            return false
        }
    }

    func remove(_ file: File) {
        do {
            try FileManager.default.removeItem(at: url(file))
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            sessionLog.error("Could not remove \(file.rawValue): \(error.localizedDescription)")
        }
    }
}

struct WindowSession {
    private let files: SessionFiles
    private(set) var owners: [CGWindowID: WindowOwner] = [:]
    private(set) var originals: [CGWindowID: OriginalWindow] = [:]
    private var lastLayout: SavedLayout?
    private var recoveryDirty = false
    private(set) var remembers = false

    init(files: SessionFiles = SessionFiles()) {
        self.files = files
    }

    mutating func setRememberLayout(_ enabled: Bool) {
        remembers = enabled

        if !enabled {
            lastLayout = nil
            files.remove(.layout)
        }
    }

    mutating func load(
        live: [CGWindowID: pid_t], strips: inout [SpaceKey: Strip], floating: inout FloatingWindows,
        lookup: (pid_t) -> WindowOwner? = WindowOwner.current
    ) {
        var processes: [pid_t: WindowOwner] = [:]
        func matches(_ id: CGWindowID, _ owner: WindowOwner) -> Bool {
            guard live[id] == owner.pid else { return false }

            if processes[owner.pid] == nil { processes[owner.pid] = lookup(owner.pid) }
            return owner.matches(processes[owner.pid])
        }
        let saved = files.read(.recovery, as: [CGWindowID: OriginalWindow].self) ?? [:]
        originals = saved.filter { matches($0.key, $0.value.owner) }
        recoveryDirty = originals.count != saved.count
        flushRecovery()
        guard remembers, let layout = files.read(.layout, as: SavedLayout.self) else { return }

        owners = layout.owners.filter { matches($0.key, $0.value) }
        let ids = Set(owners.keys)
        strips = layout.rows.compactMapValues { Strip(snapshot: $0, matching: ids) }
        floating.restore(layout.overrides.filter { owners[$0.key]?.pid == $0.value.owner })
    }

    /// Journal new originals before the first render. Never replace them with a
    /// subsequent tiled frame. Floating releases ownership of the original.
    mutating func capture(
        visible: WindowInventory, candidates: Set<CGWindowID>, groups: [CGDirectDisplayID: [CGWindowID]],
        screens: [CGDirectDisplayID: DisplayArea], lookup: (pid_t) -> WindowOwner? = WindowOwner.current
    ) {
        let tiled = Set(groups.values.joined())
        owners = owners.filter { visible.existing.contains($0.key) }
        for id in candidates {
            guard let pid = visible.owners[id] else { continue }

            if owners[id]?.pid != pid { owners[id] = lookup(pid) }
        }
        let count = originals.count
        originals = originals.filter { id, original in
            visible.existing.contains(id) && (!candidates.contains(id) ||
                (tiled.contains(id) && owners[id] == original.owner))
        }
        recoveryDirty = recoveryDirty || originals.count != count
        for (display, windows) in groups {
            guard let area = screens[display] else { continue }

            for id in windows where originals[id] == nil {
                guard let owner = owners[id], let frame = visible.bounds[id] else { continue }

                originals[id] = OriginalWindow(owner: owner, display: display, bounds: area.bounds, frame: frame)
                recoveryDirty = true
            }
        }
        flushRecovery()
    }

    mutating func complete(_ ids: Set<CGWindowID>) {
        guard !ids.isEmpty else { return }

        for id in ids { originals[id] = nil }
        recoveryDirty = true
        flushRecovery()
    }

    private mutating func flushRecovery() {
        guard recoveryDirty else { return }

        if originals.isEmpty {
            files.remove(.recovery)
            recoveryDirty = false
        } else {
            recoveryDirty = !files.write(originals, to: .recovery)
        }
    }

    mutating func save(strips: [SpaceKey: Strip], floating: FloatingWindows) {
        guard remembers else { return }

        let layout = SavedLayout(owners: owners, rows: strips.mapValues(\.snapshot), overrides: floating.overrides)
        guard layout != lastLayout else { return }

        if files.write(layout, to: .layout) { lastLayout = layout }
    }
}

extension Desktop {
    func beginSession(rememberLayout: Bool, screens: [CGDirectDisplayID: DisplayArea]) async {
        session.setRememberLayout(rememberLayout)
        guard !sessionLoaded else { return }

        loadSession()
        // An interrupted session can leave windows beyond even the discovery
        // area. Bring them within reach before the first inventory scan.
        _ = await WindowRestoration.pause.apply(session.originals, screens: screens)
    }

    private func loadSession() {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return }

        var live: [CGWindowID: pid_t] = [:]
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }

            live[id] = pid
        }
        session.load(live: live, strips: &strips, floating: &floating)
        sessionLoaded = true
    }

    func setRememberLayout(_ enabled: Bool) {
        session.setRememberLayout(enabled)
        scheduleLayoutSave()
    }

    func scheduleLayoutSave() {
        guard session.remembers, pendingSave == nil else { return }

        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await self?.saveLayout()
        }
    }

    private func saveLayout() {
        pendingSave = nil
        session.save(strips: strips, floating: floating)
    }

    func stopSession(_ mode: WindowRestoration, screens: [CGDirectDisplayID: DisplayArea]) async {
        await finishMotion(cancelled: true)
        // Non-enhanced apps also have outstanding writes. Wait for those before
        // touching the same windows, even when there was no enhanced AX session.
        if let writes = renderer.pendingWrites {
            await withCheckedContinuation { continuation in
                writes.notify(queue: .global()) { continuation.resume() }
            }
        }
        renderer.collectFrames()
        pendingSave?.cancel()

        if sessionLoaded {
            saveLayout()
        } else {
            // A trial may expire between a crash and the next launch. Recover
            // without enabling tiling or overwriting the user's saved layout.
            guard mode == .restore, AXIsProcessTrusted() else { return }

            loadSession()
            sessionLoaded = false
        }
        let completed = await mode.apply(session.originals, screens: screens)

        if mode.endsManagement { session.complete(completed) }
    }

    func recoverDisconnectedDisplays(
        previous: [CGDirectDisplayID: DisplayArea], screens: [CGDirectDisplayID: DisplayArea]
    ) async {
        if previous.keys.contains(where: { screens[$0] == nil }), !screens.isEmpty {
            // A window may have moved to another display since its frame was recorded.
            _ = await WindowRestoration.pause.apply(session.originals, screens: screens)
        }
    }

    func captureGroups(
        _ scan: Scan, visible: WindowInventory, request: ScanRequest, switched: Bool
    ) -> [CGDirectDisplayID: [CGWindowID]] {
        let groups = floating.tiledGroups(
            scan.groups, visible: visible, rules: visible.applicationRules(request.settings.applications),
            toggle: request.reason == .toggleFloating ? scan.focus.window() : nil,
            placements: renderer.placements,
            screens: request.screens,
            learnConstraints: !request.reason.isSwitching && !switched
        )
        session.capture(
            visible: visible, candidates: Set(scan.groups.values.joined()), groups: groups, screens: request.screens
        )
        return groups
    }

    func orderedWindows(_ visible: [CGWindowID], key: SpaceKey) -> [CGWindowID] {
        guard strips[key]?.order.isEmpty != false else { return visible }

        return visible.sorted { first, second in
            let left = renderer.placements[first]?.frame.minX ?? 0
            let right = renderer.placements[second]?.frame.minX ?? 0
            return left == right ? first < second : left < right
        }
    }
}
