import AppKit
import ApplicationServices
import os
import QuartzCore

private let log = Logger(subsystem: "timwehrle.WindowRow", category: "Desktop")

private struct AXTimeout: Error {}

private func succeeded(_ result: AXError) throws(AXTimeout) -> Bool {
    if result == .cannotComplete {
        throw AXTimeout()
    }
    return result == .success
}

struct Drag: Sendable {
    let id: CGWindowID
    let initial: CGRect
    let started: TimeInterval
    var held = true
    var didDrag = false

    func resize(to frame: CGRect, continuing edge: Strip.Resize.Edge? = nil) -> Strip.Resize? {
        guard frame.width != initial.width || edge != nil else { return nil }

        let left = abs(frame.minX - initial.minX)
        let right = abs(frame.maxX - initial.maxX)
        return Strip.Resize(
            id: id, edge: edge ?? (left > right ? .left : .right),
            width: Int(frame.width.rounded())
        )
    }

    static func begin(at time: TimeInterval, windowNumber number: Int) -> Drag? {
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
    func attribute(_ name: String) throws(AXTimeout) -> CFTypeRef? {
        var value: CFTypeRef?
        guard try succeeded(AXUIElementCopyAttributeValue(self, name as CFString, &value)) else {
            return nil
        }

        return value
    }

    func writable(_ name: String) throws(AXTimeout) -> Bool {
        var allowed = DarwinBoolean(false)
        return try succeeded(AXUIElementIsAttributeSettable(self, name as CFString, &allowed))
            && allowed.boolValue
    }

    func windowID() throws(AXTimeout) -> CGWindowID? {
        var id: CGWindowID = 0
        AXUIElementSetMessagingTimeout(self, 0.1)
        return try succeeded(_AXUIElementGetWindow(self, &id)) ? id : nil
    }

    func tileLocation(
        bounds: [CGWindowID: CGRect],
        screens: [CGDirectDisplayID: DisplayArea]
    ) throws(AXTimeout) -> (CGWindowID, CGDirectDisplayID)? {
        guard let id = try windowID(), let frame = bounds[id],
              try attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              try attribute(kAXMinimizedAttribute) as? Bool != true,
              try attribute("AXFullScreen") as? Bool != true,
              try writable(kAXPositionAttribute),
              try writable(kAXSizeAttribute)
        else { return nil }

        let overlaps = screens.mapValues { area in
            let overlap = frame.intersection(area.bounds)
            return overlap.width * overlap.height
        }
        guard let best = overlaps.max(by: { $0.value < $1.value }), best.value > 0 else { return nil }

        return (id, best.key)
    }

    func activate(app: AXUIElement, bringForward: Bool) throws(AXTimeout) {
        AXUIElementSetMessagingTimeout(self, 0.1)
        defer { AXUIElementSetMessagingTimeout(self, 0.03) }

        // Some apps support raising a window but not setting AXMain. Continue
        // through unsupported actions, stopping on a communication timeout.
        _ = try succeeded(AXUIElementSetAttributeValue(self, kAXMainAttribute as CFString, kCFBooleanTrue))

        if bringForward, !Task.isCancelled {
            _ = try succeeded(AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue))
        }

        if !Task.isCancelled {
            _ = try succeeded(AXUIElementPerformAction(self, kAXRaiseAction as CFString))
        }
    }

    func setSize(_ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }

        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value)
    }

    func setPosition(_ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }

        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value)
    }
}

private struct VisibleWindows {
    var bounds: [CGWindowID: CGRect] = [:]
    var owners: [CGWindowID: pid_t] = [:]
    var processes: [pid_t] = []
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

/// Owns the window handles and serializes scans and frames off the UI thread.
actor Desktop {
    private var strips: [CGDirectDisplayID: Strip] = [:]
    private var lastMove: TimeInterval?
    private var lastResize: (started: TimeInterval, edge: Strip.Resize.Edge)?
    private var windows: [CGWindowID: AXUIElement] = [:]
    private var placements: [CGWindowID: WindowPlacement] = [:]
    private var owners: [CGWindowID: pid_t] = [:]
    private var recovery = WindowRecovery()
    private var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var screens: [CGDirectDisplayID: DisplayArea] = [:]

    private var slides: [CGDirectDisplayID: Slide] = [:]
    private var focusedWindow: CGWindowID?

    private func focusRing() -> FocusRing? {
        guard let id = focusedWindow, let frame = placements[id]?.frame,
              screens.values.contains(where: { frame.intersects($0.viewport) }) else { return nil }

        return FocusRing(id: id, frame: frame)
    }

    private func focusedID(in app: AXUIElement) throws(AXTimeout) -> CGWindowID? {
        guard let value = try app.attribute(kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }

        // AX returns an untyped CF object. The type ID above guarantees this cast.
        // swiftlint:disable:next force_cast
        return try (value as! AXUIElement).windowID()
    }

    private func canActivate(_ id: CGWindowID) -> Bool {
        guard let pid = owners[id] else { return false }

        return windows[id] != nil && !recovery.isWaiting(pid)
    }

    struct AppOrder: Sendable {
        let pids: [pid_t]
        let index: Int
    }

    private func appOrder() -> AppOrder? {
        guard let focusedWindow, let strip = strips.values.first(where: { $0.order.contains(focusedWindow) }),
              let index = strip.order.firstIndex(of: focusedWindow) else { return nil }

        let pids = strip.order.compactMap { owners[$0] }
        guard pids.count == strip.order.count else { return nil }

        return AppOrder(pids: pids, index: index)
    }

    func cycle(
        steps: Int,
        fallback: CGDirectDisplayID,
        animated: Bool,
        settings: Settings
    ) -> (display: CGDirectDisplayID, target: FocusTarget, order: AppOrder?, moving: Bool, ring: FocusRing?)? {
        guard !Task.isCancelled else { return nil }

        let current = focusedWindow
        let display = current.flatMap { id in groups.first { $0.value.contains(id) }?.key } ?? fallback
        guard let id = strips[display]?.neighbor(of: current, steps: steps, available: canActivate),
              let pid = owners[id], !Task.isCancelled
        else { return nil }

        focusedWindow = id
        layout(display, settings: settings, focused: id, animated: animated)
        return (display, FocusTarget(id: id, pid: pid), appOrder(), slides.values.contains { $0.moving }, focusRing())
    }

    /// Never query other processes or rebuild window order on the frame path.
    func advance(
        deltas: [CGDirectDisplayID: Int],
        direct: Set<CGDirectDisplayID>,
        frameStart: TimeInterval,
        time: TimeInterval,
        animated: Bool
    ) -> (moving: Bool, ring: FocusRing?) {
        for display in screens.keys {
            guard !Task.isCancelled, var slide = slides[display] else { continue }

            let previous = slide.position

            if let delta = deltas[display], delta != 0 {
                strips[display]?.pan(by: delta)

                if let target = strips[display]?.scroll {
                    slide.scroll(to: target, frameStart: frameStart, animated: animated && !direct.contains(display))
                }
            }
            slide.advance(to: time)
            slides[display] = slide

            if slide.position != previous {
                render(display, offset: slide.position, positionOnly: true)
            }
        }
        return (slides.values.contains { $0.moving }, focusRing())
    }

    private func visibleWindows() -> VisibleWindows? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        var visible = VisibleWindows()
        for info in snapshot {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let frame = windowFrame(info)
            else { continue }

            visible.bounds[id] = frame
            visible.owners[id] = pid

            if !visible.processes.contains(pid) {
                visible.processes.append(pid)
            }
        }
        return visible
    }

    private func resizingWindow(for drag: Drag?, in bounds: [CGWindowID: CGRect]) -> Strip.Resize? {
        guard let drag, drag.didDrag, let frame = bounds[drag.id] else { return nil }

        // Remember the edge if the pointer returns to its starting position.
        let edge = lastResize?.started == drag.started ? lastResize?.edge : nil
        guard let resize = drag.resize(to: frame, continuing: edge) else { return nil }

        lastResize = (drag.started, resize.edge)
        return resize
    }

    private func liveResize(
        _ resize: Strip.Resize,
        visible: VisibleWindows,
        screens: [CGDirectDisplayID: DisplayArea],
        settings: Settings
    ) {
        // Reuse the last AX scan while the app tracks the pointer. The release
        // does a full scan, including any windows that opened or closed.
        guard let (display, ids) = groups.first(where: { $0.value.contains(resize.id) }),
              screens[display] == self.screens[display],
              ids.allSatisfy({ visible.owners[$0] == owners[$0] }) else { return }

        for id in ids {
            if let frame = visible.bounds[id] {
                placements[id]?.observe(frame)
            }
        }
        layout(display, settings: settings, focused: resize.id, resize: resize, held: true, animated: false)
    }

    private func movingWindow(for drag: Drag?, in bounds: [CGWindowID: CGRect]) -> CGWindowID? {
        // A resize or selection isn't a move. Keep tracking a drag that returns to its starting point.
        guard let drag, let frame = bounds[drag.id], frame.size == drag.initial.size else { return nil }

        let moved = abs(frame.minX - drag.initial.minX) >= 4 || abs(frame.minY - drag.initial.minY) >= 4
        guard moved || lastMove == drag.started else { return nil }

        lastMove = drag.started
        return drag.id
    }

    struct Snapshot {
        let apps: [pid_t]
        let order: AppOrder?
        let motion: CGDirectDisplayID?
        let target: FocusTarget?
        let ring: FocusRing?
    }

    func tile(
        screens: [CGDirectDisplayID: DisplayArea],
        frontmost: pid_t?,
        settings: Settings,
        interaction: (drag: Drag?, scrolled: CGDirectDisplayID?),
        animated: Bool
    ) -> Snapshot? {
        let start = CACurrentMediaTime()
        defer {
            let elapsed = CACurrentMediaTime() - start

            if elapsed > 0.1, !Task.isCancelled {
                log.notice("Desktop scan took \(elapsed) seconds")
            }
        }
        guard let visible = visibleWindows() else { return nil }

        let drag = interaction.drag
        let resize = resizingWindow(for: drag, in: visible.bounds)

        if let resize, drag?.held == true {
            liveResize(resize, visible: visible, screens: screens, settings: settings)
            return nil
        }

        let moving = resize == nil ? movingWindow(for: drag, in: visible.bounds) : nil

        if moving == nil, drag?.held == true {
            return nil
        }

        let scan = scanWindows(visible, screens: screens, frontmost: frontmost, now: start)
        guard !Task.isCancelled else { return nil }

        recovery.finishScan(startedAt: start)
        let candidate = scan.focused ?? focusedWindow
        let focused: CGWindowID? = candidate.flatMap { id in
            guard let frontmost, visible.owners[id] == frontmost,
                  scan.groups.values.contains(where: { $0.contains(id) }) else { return nil }

            return id
        }
        focusedWindow = focused
        slides = slides.filter { screens[$0.key] == self.screens[$0.key] && screens[$0.key] != nil }
        windows = scan.windows
        groups = scan.groups
        placements = placements.filter { visible.owners[$0.key] == owners[$0.key] && visible.bounds[$0.key] != nil }
        owners = visible.owners
        for id in windows.keys {
            guard let frame = visible.bounds[id] else { continue }

            if let expected = placements[id]?.frame, expected.size != frame.size {
                log.debug("Window \(id) size differs from last layout: \(frame.width) × \(frame.height)")
            }
            placements[id, default: WindowPlacement(frame: frame)].observe(frame)
        }
        self.screens = screens
        for display in screens.keys {
            layout(
                display,
                settings: settings,
                focused: focused,
                moving: moving,
                resize: resize,
                held: drag?.held == true,
                animated: animated && moving == nil && resize == nil
            )
        }
        let target = settleFocus(on: interaction.scrolled, current: scan.focused)
        return Snapshot(
            apps: scan.managed,
            order: appOrder(),
            motion: slides.first { $0.value.moving }?.key,
            target: target,
            ring: drag?.held == true ? nil : focusRing()
        )
    }

    private func settleFocus(on display: CGDirectDisplayID?, current: CGWindowID?) -> FocusTarget? {
        guard let display, let area = screens[display], let current, current == focusedWindow,
              var strip = strips[display],
              let id = strip.settleFocus(current: current, viewport: Int(area.viewport.width), available: canActivate),
              let pid = owners[id] else { return nil }

        strips[display] = strip
        focusedWindow = id
        return FocusTarget(id: id, pid: pid)
    }

    private func layout(
        _ display: CGDirectDisplayID,
        settings: Settings,
        focused: CGWindowID? = nil,
        moving: CGWindowID? = nil,
        resize: Strip.Resize? = nil,
        held: Bool = false,
        animated: Bool
    ) {
        guard !Task.isCancelled, let screen = screens[display] else { return }

        let area = screen.viewport
        guard area.width >= 64, area.height >= 64 else { return }

        let target = moving.flatMap { id in placements[id].map { (id, Int($0.frame.midX - area.minX)) } }
        let strip = strips[display, default: Strip()].arrange(
            groups[display] ?? [],
            focused: focused,
            viewport: Int(area.width),
            settings: settings,
            drag: target,
            resize: resize
        )
        var slide = slides[display] ?? Slide(at: strip.scroll)
        slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
        slides[display] = slide
        render(display, offset: slide.position, excluding: held ? (resize?.id ?? moving) : nil)
    }

    private func render(
        _ display: CGDirectDisplayID,
        offset: Int,
        excluding: CGWindowID? = nil,
        positionOnly: Bool = false
    ) {
        guard let screen = screens[display], let strip = strips[display] else { return }

        var moves: [FrameMove] = []
        for (index, id) in strip.order.enumerated() where id != excluding {
            guard !Task.isCancelled else { return }
            guard let window = windows[id], let pid = owners[id], recovery.canMove(pid, now: CACurrentMediaTime()),
                  var placement = placements[id] else { continue }

            let frame = screen.frame(
                offset: strip.leftEdge(at: index, scrollOffset: offset),
                width: strip.width(of: id)
            )
            guard frame != placement.frame else { continue }

            if positionOnly {
                guard frame.origin != placement.frame.origin else { continue }

                // AXUIElement is not Sendable. Each handle belongs to one move,
                // accessed under its lock while this actor waits synchronously.
                let handle = OSAllocatedUnfairLock(uncheckedState: window)
                moves.append(FrameMove(id: id, pid: pid, point: frame.origin) { point in
                    handle.withLockUnchecked { $0.setPosition(point) }
                })
                continue
            }

            AXUIElementSetMessagingTimeout(window, 0.1)
            defer { AXUIElementSetMessagingTimeout(window, 0.03) }
            let result = placement.move(
                to: frame, now: CACurrentMediaTime(),
                setSize: window.setSize, setPosition: window.setPosition
            )
            placements[id] = placement

            checkMove(result, id: id, pid: pid)
        }

        let results = FrameMove.perform(moves)
        let stalled = Set(moves.filter { results[$0.id] == .cannotComplete }.map(\.pid))
        for move in moves {
            guard let result = results[move.id] else { continue }

            if result == .success {
                if !stalled.contains(move.pid) { recovery.moved(move.pid) }
                placements[move.id]?.recordPosition(move.point)
            } else if result == .cannotComplete {
                recovery.missedFrame(move.pid, now: CACurrentMediaTime())
            } else {
                checkMove(result, id: move.id, pid: move.pid)
            }
        }
    }

    private func checkMove(_ result: AXError, id: CGWindowID, pid: pid_t) {
        if result == .cannotComplete {
            timedOut(pid)
        } else if result != .success {
            log.debug("Window \(id) move failed with AX error \(result.rawValue)")
        }
    }

    private func timedOut(_ pid: pid_t) {
        recovery.timedOut(pid, now: CACurrentMediaTime())
        log.notice("Accessibility timeout for process \(pid), deferring until a later scan")
    }
}

private extension Desktop {
    struct Scan {
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var managed: [pid_t] = []
        var focused: CGWindowID?
    }

    func scanWindows(
        _ visible: VisibleWindows,
        screens: [CGDirectDisplayID: DisplayArea],
        frontmost: pid_t?,
        now: TimeInterval
    ) -> Scan {
        var scan = Scan()
        for pid in visible.processes {
            guard !Task.isCancelled else { break }

            if recovery.canScan(pid, now: now) {
                do {
                    if try scanApplication(pid, visible, screens, frontmost: frontmost, into: &scan) {
                        continue
                    }
                } catch {
                    timedOut(pid)
                }
            }

            // Preserve slots, never AX handles. A closed or hidden window must
            // disappear even while its owner is unresponsive.
            for (display, ids) in groups where screens[display] != nil {
                let pending = WindowRecovery.retainedWindows(
                    in: ids, for: pid, previous: owners, visible: visible.owners
                )
                guard !pending.isEmpty else { continue }

                scan.groups[display, default: []].append(contentsOf: pending)

                if scan.managed.last != pid {
                    scan.managed.append(pid)
                }
            }
        }
        return scan
    }

    func scanApplication(
        _ pid: pid_t,
        _ visible: VisibleWindows,
        _ screens: [CGDirectDisplayID: DisplayArea],
        frontmost: pid_t?,
        into scan: inout Scan
    ) throws(AXTimeout) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { return false }

        if pid == frontmost {
            scan.focused = try focusedID(in: app)
        }

        // Commit the process together so a timeout halfway through cannot
        // duplicate columns when we fall back to the last scan.
        var found: [(CGWindowID, CGDirectDisplayID, AXUIElement)] = []
        for window in items {
            guard !Task.isCancelled else { return false }
            guard let (id, display) = try window.tileLocation(bounds: visible.bounds, screens: screens),
                  visible.owners[id] == pid else { continue }

            AXUIElementSetMessagingTimeout(window, 0.03)
            found.append((id, display, window))
        }

        if !found.isEmpty {
            scan.managed.append(pid)
        }
        for (id, display, window) in found {
            scan.windows[id] = window
            scan.groups[display, default: []].append(id)
        }
        return true
    }
}
