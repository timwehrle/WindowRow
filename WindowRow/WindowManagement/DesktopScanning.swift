import AppKit
import ApplicationServices
import Foundation
import os
import QuartzCore

enum ScanReason: Equatable, Sendable {
    case poll
    case inventoryChanged
    case focusChanged
    case created(pid_t)
    case recheck(pid_t)
    case windowsChanged
    case toggleFloating
    case spaceChanged

    var isSwitching: Bool { self == .spaceChanged }
    var canSkipUnchanged: Bool { self == .poll || self == .inventoryChanged }
    var isInterruptible: Bool { self != .spaceChanged && self != .toggleFloating }

    private var priority: Int {
        switch self {
        case .poll: -1
        case .inventoryChanged: 0
        case .focusChanged: 1
        case .recheck: 1
        case .created: 2
        case .windowsChanged: 3
        case .toggleFloating: 4
        case .spaceChanged: 5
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
    struct IdleSignature: Equatable {
        let spaces: DisplaySpaces
        let bounds: [CGWindowID: CGRect]
        let owners: [CGWindowID: pid_t]
        let existing: Set<CGWindowID>
        let screens: [CGDirectDisplayID: DisplayArea]
        let frontmost: pid_t?
        let settings: Settings
        let voiceOverEnabled: Bool
    }

    struct Selection {
        let display: CGDirectDisplayID
        let target: FocusTarget?
        let presentation: StripPresentation
        let moving: Bool
        let ring: FocusRing?
    }

    enum FocusUpdate {
        case focused(Selection)
        case needsScan
    }

    struct ScanApplyContext {
        let visible: WindowInventory
        let spaces: DisplaySpaces
        let request: ScanRequest
        let drag: Drag?
        let moving: CGWindowID?
        let resize: Strip.Resize?
        let idleSignature: IdleSignature

        func expectedSignature(
            groups: [CGDirectDisplayID: [CGWindowID]], targetFrame: (CGWindowID) -> CGRect?
        ) -> IdleSignature {
            var bounds = visible.bounds
            for id in groups.values.joined() {
                if let target = targetFrame(id) { bounds[id] = target }
            }
            return IdleSignature(
                spaces: spaces, bounds: bounds, owners: visible.owners,
                existing: visible.existing, screens: request.screens, frontmost: request.frontmost,
                settings: request.settings, voiceOverEnabled: request.voiceOverEnabled
            )
        }

        func snapshot(
            scan: Scan, presentation: StripPresentation, motion: CGDirectDisplayID?,
            target: FocusTarget?, ring: FocusRing?
        ) -> Snapshot {
            Snapshot(
                observedPIDs: visible.processes,
                observedWindows: observedWindows(from: scan),
                existingWindows: visible.existing,
                presentation: presentation,
                fullscreenDisplays: spaces.fullscreenDisplays,
                motion: motion,
                target: target,
                ring: ring
            )
        }

        func observedWindows(from scan: Scan) -> [ObservedWindow] {
            scan.windows.compactMap { id, element in
                visible.owners[id].map { ObservedWindow(id: id, pid: $0, element: element) }
            }
        }
    }

    enum LayoutMode {
        case scan(moving: CGWindowID?, resize: Strip.Resize?, revealFocus: Bool, switched: Bool)
        case preset(CGWindowID)

        var moving: CGWindowID? {
            if case let .scan(moving, _, _, _) = self { moving } else { nil }
        }

        var resize: Strip.Resize? {
            if case let .scan(_, resize, _, _) = self { resize } else { nil }
        }

        var preset: CGWindowID? {
            if case let .preset(id) = self { id } else { nil }
        }

        var revealFocus: Bool {
            if case let .scan(_, _, revealFocus, _) = self { revealFocus } else { false }
        }

        var switched: Bool {
            if case let .scan(_, _, _, switched) = self { switched } else { false }
        }
    }

    enum ScanResult {
        case missionControl
        case retry(SpaceScan?)
        case ready(Snapshot)
    }

    struct Snapshot {
        var settleAt: TimeInterval?
        var observedPIDs: [pid_t] = []
        var observedWindows: [ObservedWindow] = []
        var existingWindows: Set<CGWindowID> = []
        let presentation: StripPresentation
        let fullscreenDisplays: Set<CGDirectDisplayID>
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
        let voiceOverEnabled: Bool

        func signature(spaces: DisplaySpaces, inventory: WindowInventory) -> IdleSignature {
            IdleSignature(
                spaces: spaces, bounds: inventory.bounds, owners: inventory.owners,
                existing: inventory.existing, screens: screens, frontmost: frontmost,
                settings: settings, voiceOverEnabled: voiceOverEnabled
            )
        }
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
        var incremental = false
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var minimized: Set<CGWindowID> = []
        var enhancedApplications: Set<pid_t> = []
        var focus = FocusSample.unavailable

        mutating func merge(_ result: Scan) {
            windows.merge(result.windows) { first, _ in first }
            groups.merge(result.groups, uniquingKeysWith: +)
            minimized.formUnion(result.minimized)
            enhancedApplications.formUnion(result.enhancedApplications)
        }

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

    /// Each child creates fresh AX handles and transfers them once to Desktop.
    /// No worker accesses a handle after publishing its result.
    private struct ProcessResult: @unchecked Sendable {
        let pid: pid_t
        var scan: Scan?
        var timedOut = false
    }

    func scanWindows(
        _ visible: WindowInventory,
        request: ScanRequest,
        spaces: DisplaySpaces,
        now: TimeInterval,
        refreshPIDs: Set<pid_t>?
    ) async -> Scan {
        let screens = request.screens.filter { spaces.active[$0.key]?.isFullscreen != true }
        guard !screens.isEmpty else { return Scan() }

        let active = Set(screens.keys.flatMap { strips[spaces.key(for: $0)]?.order ?? [] })
        let candidates = visible.processes.filter {
            (refreshPIDs?.contains($0) ?? true) && renderer.recovery.canScan($0, now: now)
        }
        performance.emitEvent("AX discovery", "querying \(candidates.count) of \(visible.processes.count) apps")
        let context = ScanContext(
            visible: visible,
            request: request,
            spaces: spaces,
            active: active,
            eligible: eligibleWindows
        )
        let results = await Self.processScans(
            candidates, context: context, managed: renderer.managedProcesses(visible: visible.owners)
        )
        guard !Task.isCancelled else { return Scan() }

        // Preserve WindowServer ordering regardless of completion order.
        var scan = Scan(incremental: refreshPIDs != nil)

        if let refreshPIDs, let discovery, let frontmost = request.frontmost, !refreshPIDs.contains(frontmost) {
            scan.focus = discovery.retainedFocus(frontmost: frontmost, visible: visible.owners)
        }

        for pid in visible.processes {
            if let refreshPIDs, !refreshPIDs.contains(pid), let discovery {
                scan.merge(discovery.retained(for: pid))
                continue
            }

            if let result = results[pid]?.scan {
                scan.merge(result)

                if pid == request.frontmost { scan.focus = result.focus }
                continue
            }

            if results[pid]?.timedOut == true { renderer.timedOut(pid) }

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

    private struct ScanContext: Sendable {
        let visible: WindowInventory
        let request: ScanRequest
        let spaces: DisplaySpaces
        let active: Set<CGWindowID>
        let eligible: [CGWindowID: pid_t]
    }

    private nonisolated static func processScans(
        _ candidates: [pid_t], context: ScanContext, managed: Set<pid_t>
    ) async -> [pid_t: ProcessResult] {
        await withTaskGroup(of: ProcessResult.self) { group in
            var results: [pid_t: ProcessResult] = [:]
            let maximumConcurrentProcesses = 4
            for (index, pid) in candidates.enumerated() {
                guard !Task.isCancelled else { break }

                if index >= maximumConcurrentProcesses, let result = await group.next() {
                    results[result.pid] = result
                }
                group.addTask {
                    do {
                        let scan = try WindowRecovery
                            .scan(previouslyManaged: managed.contains(pid)) { () throws(AXTimeout) in
                                try scanApplication(pid, context: context)
                            }
                        return ProcessResult(pid: pid, scan: scan)
                    } catch {
                        return ProcessResult(pid: pid, timedOut: true)
                    }
                }
            }
            for await result in group { results[result.pid] = result }
            return results
        }
    }

    private nonisolated static func scanApplication(_ pid: pid_t, context: ScanContext) throws(AXTimeout) -> Scan? {
        let visible = context.visible
        let spaces = context.spaces
        let screens = context.request.screens
        var scan = Scan()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement]

        if items?.isEmpty != false, visible.owners.values.contains(pid), app.enableManualAccessibility() {
            items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement]
        }
        guard let items else { return nil }

        if pid == context.request.frontmost {
            scan.focus.read { () throws(AXTimeout) in
                try app.element(kAXFocusedWindowAttribute)?.windowID()
            }
        }

        if !context.request.voiceOverEnabled, !items.isEmpty,
           (try? app.attribute("AXEnhancedUserInterface")) as? Bool == true
        {
            scan.enhancedApplications.insert(pid)
        }

        // Commit the process together so a timeout halfway through cannot
        // duplicate columns when we fall back to the last scan.
        for window in items {
            guard !Task.isCancelled else { return nil }
            guard let id = try window.windowID() else { continue }

            // Off-Space windows only matter if an active strip is waiting for them.
            guard visible.owners[id] == pid || context.active.contains(id) else { continue }

            let attributes = try WindowAttributes(window: window, cached: context.eligible[id] == pid)

            if attributes.minimized {
                scan.minimized.insert(id)
                continue
            }
            guard let (id, display) = try window.tileLocation(
                      id: id, bounds: visible.bounds, screens: screens, attributes: attributes
                  ),
                  visible.owners[id] == pid,
                  spaces.belongsToActiveSpace(id, on: display) else { continue }

            AXUIElementSetMessagingTimeout(window, 0.03)
            guard spaces.active[display]?.isFullscreen != true else { continue }

            scan.windows[id] = window
            scan.groups[display, default: []].append(id)
        }
        return scan
    }
}

extension WindowManager {
    func scan(
        drag: Drag?, settled: CGDirectDisplayID?, reason: ScanReason
    ) async -> Desktop.Snapshot? {
        var previous: SpaceScan?
        var observedPID: pid_t?
        let quickAttempts = 8
        var attempts = 0
        while !Task.isCancelled {
            let current = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
            areas = current.isEmpty ? areas : current
            guard let fallback = fallbackDisplay else { return nil }

            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier

            if pid != observedPID {
                observedPID = pid
                Task { [observer] in await observer.observe(pid) }
            }
            let request = Desktop.ScanRequest(
                screens: areas, frontmost: pid, fallback: fallback, reason: reason,
                settings: settings, drag: drag, scrolled: settled,
                animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                voiceOverEnabled: NSWorkspace.shared.isVoiceOverEnabled
            )
            switch await desktop.tile(request, previous: previous) {
            case .missionControl:
                if !Task.isCancelled { missionControlEntered() }
                return nil
            case let .ready(snapshot): return snapshot
            case let .retry(sample):
                previous = sample
                attempts += 1
                // Keep a slow recovery scan alive during a switch even with a long poll interval.
                // Never enable navigation against the previous Space's windows.
                guard attempts < quickAttempts || reason.isSwitching else { return nil }
                guard hasAccess else {
                    accessLost()
                    return nil
                }

                do {
                    try await Task.sleep(for: .milliseconds(attempts < quickAttempts ? (sample == nil ? 80 : 32) : 500))
                } catch { return nil }
            case nil: return nil
            }
        }
        return nil
    }
}
