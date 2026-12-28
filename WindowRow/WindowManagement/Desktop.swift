import AppKit
import ApplicationServices
import os
import QuartzCore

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
              let frame = currentWindowFrame(id)
        else { return nil }

        return Drag(id: id, initial: frame, started: time)
    }
}

private func currentWindowFrame(_ id: CGWindowID) -> CGRect? {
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

    init(_ snapshot: [[String: Any]]) {
        for info in snapshot {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }

            // Inactive Spaces, hidden apps and minimized windows still own their slots.
            existing.insert(id)
            guard info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let frame = windowFrame(info)
            else { continue }

            bounds[id] = frame
            owners[id] = pid

            if !processes.contains(pid) {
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

/// Owns the window handles and serializes scans and frames off the UI thread.
actor Desktop {
    private var strips: [SpaceKey: Strip] = [:]
    private var spaces = DisplaySpaces.empty
    private var existingWindows: Set<CGWindowID> = []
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

    private var focusedDisplay: CGDirectDisplayID? {
        focusedWindow.flatMap { id in groups.first { $0.value.contains(id) }?.key }
    }

    private func focusRing(afterLayout: Bool = false) -> FocusRing? {
        if afterLayout, let id = focusedWindow {
            placements[id]?.confirmResize { currentWindowFrame(id) }

            if #available(macOS 26, *), placements[id]?.cornerRadius == nil {
                let radius = windowCornerRadius(id)
                placements[id]?.cornerRadius = radius >= 0 ? radius : FocusRing.fallbackRadius
            }
        }

        guard let id = focusedWindow, let frame = placements[id]?.frame,
              screens.values.contains(where: { frame.intersects($0.viewport) }) else { return nil }

        return FocusRing(id: id, frame: frame, windowRadius: placements[id]?.cornerRadius)
    }

    private func canActivate(_ id: CGWindowID) -> Bool {
        guard let pid = owners[id] else { return false }

        return windows[id] != nil && !recovery.isWaiting(pid)
    }

    private func spaceKey(for display: CGDirectDisplayID) -> SpaceKey {
        spaces.key(for: display)
    }

    private func presentation(on display: CGDirectDisplayID) -> StripPresentation {
        StripPresentation(display: display, spaces: spaces, strip: strips[spaceKey(for: display)], owners: owners)
    }

    struct Selection {
        let display: CGDirectDisplayID
        let target: FocusTarget
        let presentation: StripPresentation
        let moving: Bool
        let ring: FocusRing?
    }

    func cycle(
        steps: Int,
        scrollDisplay: CGDirectDisplayID?,
        fallback: CGDirectDisplayID,
        animated: Bool,
        settings: Settings
    ) -> Selection? {
        guard !Task.isCancelled else { return nil }

        let focusedDisplay = focusedDisplay
        let display = scrollDisplay ?? focusedDisplay ?? fallback
        let current = display == focusedDisplay ? focusedWindow : nil
        guard let id = strips[spaceKey(for: display)]?.neighbor(
                  of: current, steps: steps, wrapping: scrollDisplay == nil, available: canActivate
              ),
              let pid = owners[id], !Task.isCancelled
        else { return nil }

        focusedWindow = id
        layout(display, settings: settings, focused: id, animated: animated)
        return Selection(
            display: display, target: FocusTarget(id: id, pid: pid), presentation: presentation(on: display),
            moving: slides.values.contains { $0.moving }, ring: focusRing(afterLayout: true)
        )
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

            let key = spaceKey(for: display)
            let previous = slide.position

            if let delta = deltas[display], delta != 0 {
                strips[key]?.pan(by: delta)

                if let target = strips[key]?.scroll {
                    slide.scroll(to: target, frameStart: frameStart, animated: animated && !direct.contains(display))
                }
            }
            slide.advance(to: time, frameStart: frameStart)
            slides[display] = slide

            if slide.position != previous {
                render(display, offset: slide.position, positionOnly: true)
            }
        }
        return (slides.values.contains { $0.moving }, focusRing())
    }

    private func windowInventory() -> WindowInventory? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        return WindowInventory(snapshot)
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
        visible: WindowInventory,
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
        guard let drag, let frame = bounds[drag.id],
              drag.moved(to: frame, continuing: lastMove == drag.started) else { return nil }

        lastMove = drag.started
        return drag.id
    }
}

// MARK: - Desktop scans

extension Desktop {
    enum ScanResult {
        case retry(SpaceScan?)
        case ready(Snapshot)
    }

    struct Snapshot {
        let presentation: StripPresentation
        let motion: CGDirectDisplayID?
        let target: FocusTarget?
        let ring: FocusRing?
    }

    struct ScanRequest: Sendable {
        let screens: [CGDirectDisplayID: DisplayArea]
        let frontmost: pid_t?
        let fallback: CGDirectDisplayID
        let switching: Bool
        let settings: Settings
        let drag: Drag?
        let scrolled: CGDirectDisplayID?
        let animated: Bool
    }

    func tile(_ request: ScanRequest, previous: SpaceScan?) -> ScanResult? {
        let screens = request.screens
        let start = CACurrentMediaTime()
        defer {
            let elapsed = CACurrentMediaTime() - start

            if elapsed > 0.1, !Task.isCancelled {
                log.notice("Desktop scan took \(elapsed) seconds")
            }
        }
        let displays = Array(screens.keys)
        let currentSpaces = DisplaySpaces.current(for: displays)
        guard currentSpaces.isComplete(comparedTo: spaces, displays: displays),
              let visible = windowInventory() else { return .retry(nil) }

        // A Space notification can arrive after the mouse-up that triggered the scan.
        let sameSpaces = displays.allSatisfy { spaces.key(for: $0) == currentSpaces.key(for: $0) }
        let drag = sameSpaces && !request.switching ? request.drag : nil
        let resize = resizingWindow(for: drag, in: visible.bounds)

        if let resize, drag?.held == true {
            liveResize(resize, visible: visible, screens: screens, settings: request.settings)
            return nil
        }

        let moving = resize == nil ? movingWindow(for: drag, in: visible.bounds) : nil

        if moving == nil, drag?.held == true {
            return nil
        }

        let scan = scanWindows(
            visible, request: request, spaces: currentSpaces, now: start
        )
        guard !Task.isCancelled else { return nil }

        if let retry = validate(
            scan, spaces: currentSpaces, frames: visible.bounds, request: request, previous: previous
        ) {
            return retry
        }

        guard !Task.isCancelled else { return nil }

        recovery.finishScan(startedAt: start)
        let switchedDisplays = commit(scan, visible: visible, spaces: currentSpaces, request: request)
        let animateLayout = request.animated && !request.switching && moving == nil && resize == nil
        for display in screens.keys {
            layout(
                display,
                settings: request.settings,
                focused: focusedWindow,
                moving: moving,
                resize: resize,
                held: drag?.held == true,
                animated: animateLayout && !switchedDisplays.contains(display)
            )
        }
        let target = settleFocus(on: request.scrolled, current: scan.focused)
        let activeDisplay = focusedDisplay ?? request.fallback
        return .ready(Snapshot(
            presentation: presentation(on: activeDisplay),
            motion: slides.first { $0.value.moving }?.key,
            target: target,
            ring: drag?.held == true ? nil : focusRing(afterLayout: true)
        ))
    }

    private func validate(
        _ scan: Scan, spaces currentSpaces: DisplaySpaces, frames: [CGWindowID: CGRect],
        request: ScanRequest, previous: SpaceScan?
    ) -> ScanResult? {
        let displays = Array(request.screens.keys)
        // A Space may change while AX is waiting on another process.
        guard currentSpaces.active == DisplaySpaces.current(for: displays).active else { return .retry(nil) }

        let sample = SpaceScan(
            displays: displays, spaces: currentSpaces, groups: scan.groups,
            frames: frames, focus: scan.focused, previous: previous
        )

        if sample.needsConfirmation(
            committed: spaces, strips: strips, switching: request.switching,
            stillAssigned: { id, display in
                !scan.minimized.contains(id) && currentSpaces.isDefinitelyOnActiveSpace(id, on: display)
            }
        ) {
            return .retry(sample)
        }

        return nil
    }

    private func commit(
        _ scan: Scan, visible: WindowInventory, spaces currentSpaces: DisplaySpaces, request: ScanRequest
    ) -> Set<CGDirectDisplayID> {
        let switchedDisplays = Set(request.screens.keys.filter { spaces.key(for: $0) != currentSpaces.key(for: $0) })
        // An incomplete list from Mission Control must not evict an inactive strip.
        if !currentSpaces.live.isEmpty {
            let recent = spaces.live.union(currentSpaces.live)
            strips = strips.filter { $0.key.space == 0 || recent.contains($0.key.space) }
        }
        spaces = currentSpaces
        existingWindows = visible.existing

        let candidate = scan.focused ?? focusedWindow
        let focused: CGWindowID? = candidate.flatMap { id in
            guard let frontmost = request.frontmost, visible.owners[id] == frontmost,
                  scan.groups.values.contains(where: { $0.contains(id) }) else { return nil }

            return id
        }
        focusedWindow = focused
        slides = slides.filter {
            request.screens[$0.key] == screens[$0.key]
                && request.screens[$0.key] != nil
                && !switchedDisplays.contains($0.key)
        }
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
        screens = request.screens
        return switchedDisplays
    }
}

// MARK: - Layout

private extension Desktop {
    func settleFocus(on display: CGDirectDisplayID?, current: CGWindowID?) -> FocusTarget? {
        guard let display, let area = screens[display], let current, current == focusedWindow else { return nil }

        let key = spaceKey(for: display)
        guard var strip = strips[key],
              let id = strip.settleFocus(current: current, viewport: Int(area.viewport.width), available: canActivate),
              let pid = owners[id] else { return nil }

        strips[key] = strip
        focusedWindow = id
        return FocusTarget(id: id, pid: pid)
    }

    func layout(
        _ display: CGDirectDisplayID,
        settings: Settings,
        focused: CGWindowID? = nil,
        moving: CGWindowID? = nil,
        resize: Strip.Resize? = nil,
        held: Bool = false,
        animated: Bool
    ) {
        guard let screen = screens[display] else { return }

        let area = screen.viewport
        guard area.width >= 64, area.height >= 64 else { return }

        let key = spaceKey(for: display)
        let target = moving.flatMap { id in placements[id].map { (id, Int($0.frame.midX - area.minX)) } }
        let strip = strips[key, default: Strip()].arrange(
            groups[display] ?? [],
            focused: focused,
            viewport: Int(area.width),
            settings: settings,
            drag: target,
            resize: resize,
            retainMissing: existingWindows.contains
        )
        var slide = slides[display] ?? Slide(at: strip.scroll)
        slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
        slides[display] = slide
        render(display, offset: slide.position, excluding: held ? (resize?.id ?? moving) : nil)
    }

    func render(
        _ display: CGDirectDisplayID,
        offset: Int,
        excluding: CGWindowID? = nil,
        positionOnly: Bool = false
    ) {
        guard let screen = screens[display], let strip = strips[spaceKey(for: display)] else { return }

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

    func checkMove(_ result: AXError, id: CGWindowID, pid: pid_t) {
        if result == .cannotComplete {
            timedOut(pid)
        } else if result != .success {
            log.debug("Window \(id) move failed with AX error \(result.rawValue)")
        }
    }

    func timedOut(_ pid: pid_t) {
        recovery.timedOut(pid, now: CACurrentMediaTime())
        log.notice("Accessibility timeout for process \(pid), deferring until a later scan")
    }
}

private extension Desktop {
    struct Scan {
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var minimized: Set<CGWindowID> = []
        var focused: CGWindowID?
    }

    func scanWindows(
        _ visible: WindowInventory,
        request: ScanRequest,
        spaces: DisplaySpaces,
        now: TimeInterval
    ) -> Scan {
        let screens = request.screens
        var scan = Scan()
        for pid in visible.processes {
            guard !Task.isCancelled else { break }

            if recovery.canScan(pid, now: now) {
                do {
                    if try scanApplication(
                        pid, visible, request: request, spaces: spaces, into: &scan
                    ) {
                        continue
                    }
                } catch {
                    timedOut(pid)
                }
            }

            // Preserve slots, never AX handles. A closed or hidden window must
            // disappear even while its owner is unresponsive.
            for display in screens.keys {
                let key = spaces.key(for: display)
                let pending = WindowRecovery.retainedWindows(
                    in: strips[key]?.order ?? [], for: pid, previous: owners, visible: visible.owners
                ).filter { spaces.belongsToActiveSpace($0, on: display) }
                guard !pending.isEmpty else { continue }

                scan.groups[display, default: []].append(contentsOf: pending)
            }
        }
        return scan
    }

    func scanApplication(
        _ pid: pid_t,
        _ visible: WindowInventory,
        request: ScanRequest,
        spaces: DisplaySpaces,
        into scan: inout Scan
    ) throws(AXTimeout) -> Bool {
        let screens = request.screens
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let items = try app.attribute(kAXWindowsAttribute) as? [AXUIElement] else { return false }

        if pid == request.frontmost {
            scan.focused = try app.element(kAXFocusedWindowAttribute)?.windowID()
        }

        // Commit the process together so a timeout halfway through cannot
        // duplicate columns when we fall back to the last scan.
        var found: [(CGWindowID, CGDirectDisplayID, AXUIElement)] = []
        for window in items {
            guard !Task.isCancelled else { return false }
            guard let id = try window.windowID() else { continue }

            // Off-Space windows only matter if an active strip is waiting for them.
            guard visible.owners[id] == pid || screens.keys.contains(where: {
                strips[spaces.key(for: $0)]?.order.contains(id) == true
            }) else { continue }

            if try window.attribute(kAXMinimizedAttribute) as? Bool == true {
                scan.minimized.insert(id)
                continue
            }
            guard let (id, display) = try window.tileLocation(id: id, bounds: visible.bounds, screens: screens),
                  visible.owners[id] == pid,
                  spaces.belongsToActiveSpace(id, on: display) else { continue }

            AXUIElementSetMessagingTimeout(window, 0.03)
            found.append((id, display, window))
        }

        for (id, display, window) in found {
            scan.windows[id] = window
            scan.groups[display, default: []].append(id)
        }
        return true
    }
}
