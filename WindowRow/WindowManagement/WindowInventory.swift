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

    static func begin(at time: TimeInterval, windowNumber number: Int) -> Drag? {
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
    private var lastUpdate = 0.0

    var isActive: Bool { drag != nil }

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
                drag = Drag.begin(at: event.timestamp, windowNumber: windowUnderPointer())
                lastUpdate = 0
            case .leftMouseUp where drag != nil:
                onBeginOrEnd()
                drag?.held = false
                onUpdate()
            case .leftMouseDragged where drag != nil && event.timestamp - lastUpdate >= 0.05:
                onDrag()
                drag?.didDrag = true
                lastUpdate = event.timestamp
                onUpdate()
            default:
                break
            }
        }
    }

    func syncMouseState() {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            drag?.held = false
        }
    }

    func finishReleasedDrag() {
        if drag?.held == false {
            drag = nil
        }
    }

    func clear() {
        drag = nil
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        drag = nil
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

struct WindowInventory {
    var existing: Set<CGWindowID> = []
    var bounds: [CGWindowID: CGRect] = [:]
    var owners: [CGWindowID: pid_t] = [:]
    var processes: [pid_t] = []

    private(set) var hasMissionControlBackdrop = false

    static func current(on screens: [CGDirectDisplayID: DisplayArea]) -> WindowInventory? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        return WindowInventory(snapshot, screens: screens)
    }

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
                  let frame = windowFrame(info)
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
    func activate(_ target: FocusTarget, frontmost: pid_t?) {
        guard !Task.isCancelled else { return }

        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        do {
            guard let items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { return }

            for window in items {
                guard !Task.isCancelled else { return }

                if try window.windowID() == target.id, !Task.isCancelled {
                    try window.activate(app: app, bringForward: target.pid != frontmost)
                    return
                }
            }
        } catch {
            log.debug("Activation timed out for process \(target.pid)")
        }
    }
}
