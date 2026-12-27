import AppKit
import ApplicationServices
import QuartzCore

struct Drag: Sendable {
    let id: CGWindowID
    let initial: CGRect
    let started: TimeInterval
    var held = true

    @MainActor static func begin(at time: TimeInterval) -> Drag? {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard let id = CGWindowID(exactly: number), id != 0,
              let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let frame = info.first.flatMap(windowFrame)
        else { return nil }

        return Drag(id: id, initial: frame, started: time)
    }
}

private func windowFrame(_ info: [String: Any]) -> CGRect? {
    guard info[kCGWindowLayer as String] as? Int == 0,
          let bounds = info[kCGWindowBounds as String] as? NSDictionary
    else { return nil }

    return CGRect(dictionaryRepresentation: bounds)
}

private extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else {
            return nil
        }

        return value
    }

    func writable(_ name: String) -> Bool {
        var allowed = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, name as CFString, &allowed) == .success
            && allowed.boolValue
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success ? id : nil
    }

    func tileLocation(
        bounds: [CGWindowID: CGRect],
        screens: [CGDirectDisplayID: DisplayArea]
    ) -> (CGWindowID, CGDirectDisplayID)? {
        guard let id = windowID, let frame = bounds[id] else { return nil }

        AXUIElementSetMessagingTimeout(self, 0.2)
        guard attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              attribute(kAXMinimizedAttribute) as? Bool != true,
              attribute("AXFullScreen") as? Bool != true,
              writable(kAXPositionAttribute),
              writable(kAXSizeAttribute)
        else { return nil }

        let overlaps = screens.mapValues { area in
            let overlap = frame.intersection(area.bounds)
            return overlap.width * overlap.height
        }
        guard let best = overlaps.max(by: { $0.value < $1.value }), best.value > 0 else { return nil }

        return (id, best.key)
    }

    func move(from old: CGRect, to frame: CGRect) {
        var size = frame.size
        var point = frame.origin

        if !Task.isCancelled, old.size != size, let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value)
        }

        if !Task.isCancelled, old.origin != point, let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value)
        }
    }
}

/// Accessibility calls can block while another app is busy. Keep them serial and off the UI thread.
actor Desktop {
    private var strips: [CGDirectDisplayID: Strip] = [:]
    private var lastMove: TimeInterval?
    private var windows: [CGWindowID: AXUIElement] = [:]
    private var frames: [CGWindowID: CGRect] = [:]
    private var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var screens: [CGDirectDisplayID: DisplayArea] = [:]

    private var slides: [CGDirectDisplayID: Slide] = [:]
    private var focusedWindow: CGWindowID?

    private func focusedID(in app: AXUIElement) -> CGWindowID? {
        guard let value = app.attribute(kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }

        // AX returns an untyped CF object. The type ID above guarantees this cast.
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement).windowID
    }

    func cycle(
        steps: Int,
        frontmost: pid_t?,
        fallback: CGDirectDisplayID,
        animated: Bool,
        settings: Settings
    ) -> CGDirectDisplayID? {
        guard !Task.isCancelled else { return nil }

        var current = focusedWindow

        if let frontmost {
            let app = AXUIElementCreateApplication(frontmost)
            AXUIElementSetMessagingTimeout(app, 0.1)

            if let id = focusedID(in: app), windows[id] != nil {
                current = id
            }
        }
        let display = current.flatMap { id in groups.first { $0.value.contains(id) }?.key } ?? fallback
        guard let id = strips[display]?.neighbor(of: current, steps: steps),
              let window = windows[id], !Task.isCancelled
        else { return nil }

        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return nil }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard !Task.isCancelled else { return nil }

        // Select the exact window even when several columns belong to the same process.
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)

        if pid != frontmost, !Task.isCancelled {
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        guard !Task.isCancelled else { return nil }

        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        focusedWindow = id
        layout(display, settings: settings, focused: id, animated: animated)
        return display
    }

    /// Never query other processes or rebuild window order on the frame path.
    func advance(
        deltas: [CGDirectDisplayID: Int],
        direct: Set<CGDirectDisplayID>,
        time: TimeInterval,
        animated: Bool
    ) -> Bool {
        for display in screens.keys {
            guard !Task.isCancelled, var slide = slides[display] else { continue }

            let previous = slide.position

            if let delta = deltas[display], delta != 0 {
                strips[display]?.pan(by: delta)

                if let target = strips[display]?.scroll {
                    slide.aim(at: target, now: time, animated: animated && !direct.contains(display))
                }
            }
            slide.advance(to: time)
            slides[display] = slide

            if slide.position != previous {
                render(display, offset: slide.position)
            }
        }
        return slides.values.contains { $0.moving }
    }

    private func visibleWindows() -> (bounds: [CGWindowID: CGRect], processes: [pid_t])? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        var bounds: [CGWindowID: CGRect] = [:]
        var processes: [pid_t] = []
        for info in snapshot {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let frame = windowFrame(info)
            else { continue }

            bounds[id] = frame

            if !processes.contains(pid) {
                processes.append(pid)
            }
        }
        return (bounds, processes)
    }

    private func movingWindow(for drag: Drag?, in bounds: [CGWindowID: CGRect]) -> CGWindowID? {
        // A resize or selection isn't a move. Keep tracking a drag that returns to its starting point.
        guard let drag, let frame = bounds[drag.id], frame.size == drag.initial.size else { return nil }

        let moved = abs(frame.minX - drag.initial.minX) >= 4 || abs(frame.minY - drag.initial.minY) >= 4
        guard moved || lastMove == drag.started else { return nil }

        lastMove = drag.started
        return drag.id
    }

    func tile(
        screens: [CGDirectDisplayID: DisplayArea],
        frontmost: pid_t?,
        settings: Settings,
        drag: Drag?,
        animated: Bool
    ) -> (apps: [pid_t], motion: CGDirectDisplayID?)? {
        guard let (bounds, processes) = visibleWindows() else { return nil }

        let moving = movingWindow(for: drag, in: bounds)

        if moving == nil, drag?.held == true {
            return nil
        }

        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var managed: [pid_t] = []
        var focused: CGWindowID?
        for pid in processes {
            guard !Task.isCancelled else { return nil }

            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.2)

            if pid == frontmost {
                focused = focusedID(in: app)
            }
            guard let items = app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { continue }

            for window in items {
                guard !Task.isCancelled else { return nil }
                guard let (id, display) = window.tileLocation(bounds: bounds, screens: screens) else { continue }

                if managed.last != pid {
                    managed.append(pid)
                }
                windows[id] = window
                groups[display, default: []].append(id)
            }
        }

        guard !Task.isCancelled else { return nil }

        focusedWindow = focused.flatMap { windows[$0] == nil ? nil : $0 }
        slides = slides.filter { screens[$0.key] == self.screens[$0.key] && screens[$0.key] != nil }
        self.windows = windows
        frames = bounds
        self.groups = groups
        self.screens = screens
        for display in screens.keys {
            layout(
                display,
                settings: settings,
                focused: focused,
                moving: moving,
                held: drag?.held == true,
                animated: animated && moving == nil
            )
        }
        return (managed, slides.first { $0.value.moving }?.key)
    }

    private func layout(
        _ display: CGDirectDisplayID,
        settings: Settings,
        focused: CGWindowID? = nil,
        moving: CGWindowID? = nil,
        held: Bool = false,
        animated: Bool
    ) {
        guard !Task.isCancelled, let screen = screens[display] else { return }

        let area = screen.viewport
        guard area.width >= 64, area.height >= 64 else { return }

        let target = moving.flatMap { id in frames[id].map { (id, Int($0.midX - area.minX)) } }
        let strip = strips[display, default: Strip()].arrange(
            groups[display] ?? [],
            focused: focused,
            viewport: Int(area.width),
            settings: settings,
            drag: target
        )
        var slide = slides[display] ?? Slide(at: strip.scroll)
        slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
        slides[display] = slide
        render(display, offset: slide.position, excluding: held ? moving : nil)
    }

    private func render(_ display: CGDirectDisplayID, offset: Int, excluding: CGWindowID? = nil) {
        guard let screen = screens[display], let strip = strips[display] else { return }

        for (index, id) in strip.order.enumerated() where id != excluding {
            guard !Task.isCancelled else { return }
            guard let old = frames[id], let window = windows[id] else { continue }

            let frame = screen.frame(
                offset: strip.leftEdge(at: index, scrollOffset: offset),
                width: strip.width
            )
            guard frame != old else { continue }

            window.move(from: old, to: frame)
            frames[id] = frame
        }
    }
}
