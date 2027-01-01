import AppKit
import ApplicationServices
import os

private let log = Logger(subsystem: "timwehrle.WindowRow", category: "Desktop")

struct Drag: Sendable {
    let id: CGWindowID
    let initial: CGRect
    let started: TimeInterval
    var held = true
    var didDrag = false

    /// A click has no geometry to reconcile. Keep a completed drag only until
    /// the release scan has captured its initial bounds.
    var released: Drag? {
        guard didDrag else { return nil }

        var result = self
        result.held = false
        return result
    }

    func moved(to frame: CGRect, continuing: Bool) -> Bool {
        guard didDrag, frame.size == initial.size else { return false }

        return continuing || abs(frame.minX - initial.minX) >= 4 || abs(frame.minY - initial.minY) >= 4
    }

    func resize(to frame: CGRect) -> Strip.Resize? {
        guard didDrag, !held, frame.width != initial.width else { return nil }

        let left = abs(frame.minX - initial.minX)
        let right = abs(frame.maxX - initial.maxX)
        return Strip.Resize(
            id: id, edge: left > right ? .left : .right,
            width: Int(frame.width.rounded())
        )
    }

    @concurrent
    static func begin(at time: TimeInterval, windowNumber number: Int) async -> Drag? {
        guard let id = CGWindowID(exactly: number), id != 0,
              let frame = currentWindowFrame(id)
        else { return nil }

        return Drag(id: id, initial: frame, started: time)
    }
}

@MainActor
final class DragMonitor {
    private var monitor: Any?
    private(set) var drag: Drag?
    private var lookup: Task<Void, Never>?
    private var pendingDrag = false
    var trackingChanged: (() -> Void)?
    private var lastUpdate = 0.0

    var isHolding: Bool { drag?.held == true || lookup != nil }

    func start(
        canTrack: @escaping () -> Bool,
        windowUnderPointer: @escaping () -> Int,
        onBeginOrEnd: @escaping () -> Void,
        onDrag: @escaping () -> Void,
        onUpdate: @escaping () -> Void
    ) {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self, canTrack() else { return }

            switch event.type {
            case .leftMouseDown:
                onBeginOrEnd()
                clear()
                let number = windowUnderPointer()
                let time = event.timestamp
                lookup = Task { [weak self] in
                    let initial = await Drag.begin(at: time, windowNumber: number)
                    guard let self, !Task.isCancelled else { return }

                    lookup = nil
                    drag = initial
                    drag?.didDrag = pendingDrag
                    trackingChanged?()

                    if pendingDrag, drag != nil { onUpdate() }
                }
                trackingChanged?()
                lastUpdate = 0
            case .leftMouseUp where isHolding:
                onBeginOrEnd()
                release()
                onUpdate()
            case .leftMouseDragged where isHolding && event.timestamp - lastUpdate >= 0.05:
                onDrag()
                pendingDrag = true
                drag?.didDrag = true
                lastUpdate = event.timestamp

                if drag != nil { onUpdate() }
            default:
                break
            }
        }
    }

    private func release() {
        lookup?.cancel()
        lookup = nil
        drag = drag?.released
        trackingChanged?()
    }

    func syncMouseState() {
        if isHolding, NSEvent.pressedMouseButtons & 1 == 0 { release() }
    }

    func finishReleasedDrag() {
        if drag?.held == false {
            clear()
        }
    }

    func clear() {
        lookup?.cancel()
        lookup = nil
        pendingDrag = false
        drag = nil
        trackingChanged?()
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        clear()
    }
}

func currentWindowFrame(_ id: CGWindowID) -> CGRect? {
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
    return info?.first.flatMap(windowFrame)
}

private func windowFrame(_ info: [String: Any]) -> CGRect? {
    guard info[kCGWindowLayer as String] as? Int == 0,
          let bounds = info[kCGWindowBounds as String] as? NSDictionary
    else { return nil }

    return CGRect(dictionaryRepresentation: bounds)
}

/// WindowServer can wait for an outstanding Core Animation transaction for
/// hundreds of milliseconds. Serialize these reads separately from Desktop so
/// a cancelled scan cannot hold up the next shortcut or queue concurrent reads.
actor WindowInventoryReader {
    func current(
        on screens: [CGDirectDisplayID: DisplayArea],
        rules: [String: Settings.ApplicationRule]
    ) -> WindowInventory? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]], !Task.isCancelled else { return nil }

        var inventory = WindowInventory(snapshot, screens: screens)
        let allowed = Set(inventory.processes.filter { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }

            return app.activationPolicy == .regular || app.bundleIdentifier.flatMap { rules[$0] } == .tile
        })
        inventory.processes.removeAll { !allowed.contains($0) }
        inventory.owners = inventory.owners.filter { allowed.contains($0.value) }
        inventory.bounds = inventory.bounds.filter { inventory.owners[$0.key] != nil }
        return inventory
    }
}

struct WindowInventory {
    var existing: Set<CGWindowID> = []
    var bounds: [CGWindowID: CGRect] = [:]
    var owners: [CGWindowID: pid_t] = [:]
    var processes: [pid_t] = []

    private(set) var hasMissionControlBackdrop = false

    init(_ snapshot: [[String: Any]], screens: [CGDirectDisplayID: DisplayArea] = [:]) {
        var seenProcesses: Set<pid_t> = []
        for info in snapshot {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }

            if #available(macOS 27, *), MissionControlObserver.isBackdrop(info, on: screens) {
                hasMissionControlBackdrop = true
                return
            }

            // Inactive Spaces, hidden apps and minimized windows still own their slots.
            existing.insert(id)
            guard info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let frame = windowFrame(info), frame.width >= 50, frame.height >= 50
            else { continue }

            bounds[id] = frame
            owners[id] = pid

            if seenProcesses.insert(pid).inserted {
                processes.append(pid)
            }
        }
    }
}

struct FocusTarget: Sendable {
    let id: CGWindowID
    let pid: pid_t
}

/// Resolve a separate AX handle so activation never changes a frame writer's timeout.
actor WindowFocus {
    private let experimentalFocus = UserDefaults.standard.bool(forKey: "WindowRowExperimentalFocus")
    private var cachedPID: pid_t?
    private var cached: [CGWindowID: AXUIElement] = [:]

    private func isFocused(_ target: FocusTarget, on app: AXUIElement) -> Bool {
        (try? app.attribute(kAXFrontmostAttribute)) as? Bool == true
            && (try? app.element(kAXFocusedWindowAttribute)?.windowID()) == target.id
    }

    private func activate(
        _ window: AXUIElement, app: AXUIElement, target: FocusTarget, frontmost: pid_t?
    ) async throws(AXTimeout) {
        if experimentalFocus, target.pid != frontmost, focusSingleWindow(target.pid, target.id) {
            for attempt in 0 ..< 3 {
                guard !Task.isCancelled else { return }

                if isFocused(target, on: app) {
                    _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                    return
                }

                if attempt < 2 {
                    try? await Task.sleep(for: .milliseconds(12))
                }
            }
        }
        guard !Task.isCancelled else { return }

        try window.activate(app: app, bringForward: target.pid != frontmost)
    }

    func activate(_ target: FocusTarget, frontmost: pid_t?) async {
        guard !Task.isCancelled else { return }

        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        do {
            if cachedPID == target.pid, let window = cached[target.id], try window.windowID() == target.id,
               !Task.isCancelled
            {
                try await activate(window, app: app, target: target, frontmost: frontmost)
                return
            }
            cachedPID = target.pid
            cached.removeAll(keepingCapacity: true)
            guard let items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { return }

            for window in items {
                guard !Task.isCancelled else { return }
                guard let id = try window.windowID() else { continue }

                cached[id] = window

                if id == target.id, !Task.isCancelled {
                    try await activate(window, app: app, target: target, frontmost: frontmost)
                    return
                }
            }
        } catch {
            log.debug("Activation timed out for process \(target.pid)")
        }
    }
}
