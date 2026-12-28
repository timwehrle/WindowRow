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
    private var renderer = WindowRenderer()
    private var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var screens: [CGDirectDisplayID: DisplayArea] = [:]

    private var slides: [CGDirectDisplayID: Slide] = [:]
    private var transitions: [CGDirectDisplayID: ResizeTransition] = [:]
    private var shifts: [CGDirectDisplayID: ColumnShifts] = [:]
    private var focusedWindow: CGWindowID?

    private var motionDisplay: CGDirectDisplayID? {
        transitions.keys.first
            ?? shifts.first { $0.value.moving }?.key
            ?? slides.first { $0.value.moving }?.key
            ?? (renderer.busy ? screens.keys.first : nil)
    }

    private var focusedDisplay: CGDirectDisplayID? {
        focusedWindow.flatMap { id in groups.first { $0.value.contains(id) }?.key }
    }

    private func settledFocusRing() -> FocusRing? {
        guard motionDisplay == nil, let id = focusedWindow else { return nil }

        renderer.confirmResize(id) { currentWindowFrame(id) }
        guard let placement = renderer.placements[id],
              screens.values.contains(where: { placement.frame.intersects($0.viewport) }) else { return nil }

        return FocusRing(id: id, frame: placement.frame, windowRadius: placement.cornerRadius)
    }

    private func spaceKey(for display: CGDirectDisplayID) -> SpaceKey {
        spaces.key(for: display)
    }

    private func presentation(on display: CGDirectDisplayID) -> StripPresentation {
        StripPresentation(
            display: display, spaces: spaces, strip: strips[spaceKey(for: display)], owners: renderer.owners
        )
    }

    struct Selection {
        let display: CGDirectDisplayID
        let target: FocusTarget?
        let presentation: StripPresentation
        let moving: Bool
        let ring: FocusRing?
    }

    func perform(
        _ action: WindowAction,
        scrollDisplay: CGDirectDisplayID?,
        fallback: CGDirectDisplayID,
        animated: Bool,
        settings: Settings
    ) -> Selection? {
        guard !Task.isCancelled else { return nil }

        renderer.collectFrames()
        let focusedDisplay = focusedDisplay
        let display = scrollDisplay ?? focusedDisplay ?? fallback
        let current = display == focusedDisplay ? focusedWindow : nil
        let key = spaceKey(for: display)
        let target: FocusTarget?
        switch action {
        case let .focus(steps):
            guard var strip = strips[key], var slide = slides[display],
                  let id = strip.neighbor(
                      of: current, steps: steps, wrapping: scrollDisplay == nil, available: renderer.canActivate
                  ), let pid = renderer.owners[id], !Task.isCancelled else { return nil }

            performance.emitEvent("Focus requested", "window \(id)")
            focusedWindow = id
            target = FocusTarget(id: id, pid: pid)
            strip.select(id, from: slide.position)
            strips[key] = strip

            // Focus changes need no size writes and must not interrupt a resize.
            let previous = slide.position
            slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
            slides[display] = slide

            if slide.position != previous {
                render(display, offset: slide.position, animationFrame: true)
            }
        case let .width(steps):
            // Keep cycling the requested width while a busy app waits for its
            // next scan. render still gates all writes on window recovery.
            guard let id = current else { return nil }

            for step in steps {
                strips[key]?.cycleWidth(of: id, increasing: step == .increase, settings: settings)
            }
            target = nil
            layout(display, settings: settings, focused: id, preset: id, animated: animated)
        }
        renderer.submitFrames()
        return Selection(
            display: display, target: target, presentation: presentation(on: display),
            moving: motionDisplay != nil, ring: settledFocusRing()
        )
    }

    /// Defer geometry readback until all displays have settled.
    func advance(
        deltas: [CGDirectDisplayID: Int],
        direct: Set<CGDirectDisplayID>,
        frameStart: TimeInterval,
        time: TimeInterval,
        animated: Bool
    ) -> (moving: Bool, ring: FocusRing?) {
        let interval = performance.beginInterval("Frame")
        defer { performance.endInterval("Frame", interval) }
        renderer.collectFrames()
        for display in screens.keys {
            guard !Task.isCancelled, var slide = slides[display] else { continue }

            let key = spaceKey(for: display)
            let previous = slide.position
            let delta = deltas[display] ?? 0

            if animated, let transition = transitions[display], transition.shouldPause(
                focused: focusedWindow, scrolling: delta != 0,
                waiting: { renderer.waitingForResize($0, now: CACurrentMediaTime()) }
            ) {
                performance.emitEvent("Resize waiting for app")
                continue
            }

            if delta != 0 {
                strips[key]?.pan(by: delta)

                if let target = strips[key]?.scroll {
                    slide.scroll(to: target, frameStart: frameStart, animated: animated && !direct.contains(display))
                }
            }
            slide.advance(to: time, frameStart: frameStart)
            slides[display] = slide

            guard transitions[display] != nil || shifts[display] != nil || slide.position != previous else { continue }

            transitions[display]?.advance(to: time, frameStart: frameStart, animated: animated)
            shifts[display]?.advance(to: time, frameStart: frameStart, animated: animated)
            render(display, offset: slide.position, animationFrame: true)

            if transitions[display]?.moving == false { transitions[display] = nil }

            if shifts[display]?.moving == false { shifts[display] = nil }
        }
        renderer.submitFrames()
        return (motionDisplay != nil, settledFocusRing())
    }

    private func windowInventory() -> WindowInventory? {
        guard !Task.isCancelled,
              let snapshot = CGWindowListCopyWindowInfo(
                  [.optionAll, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        return WindowInventory(snapshot)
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
        guard !Task.isCancelled, renderer.prepareScan() else { return .retry(previous) }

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
        let moving = movingWindow(for: drag, in: visible.bounds)

        // Reorder moves live, but leave native resizes to the app until mouse-up.
        if moving == nil, drag?.held == true {
            return nil
        }
        let resize = drag.flatMap { drag in
            visible.bounds[drag.id].flatMap { drag.resize(to: $0) }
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

        renderer.recovery.finishScan(startedAt: start)
        let switchedDisplays = commit(scan, visible: visible, spaces: currentSpaces, request: request)
        let animateLayout = request.animated && !request.switching && moving == nil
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
        let target = settleFocus(on: request.scrolled, current: scan.focus.window())
        let activeDisplay = focusedDisplay ?? request.fallback
        return .ready(Snapshot(
            presentation: presentation(on: activeDisplay),
            motion: motionDisplay,
            target: target,
            ring: drag?.held == true ? nil : settledFocusRing()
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
            frames: frames, focus: scan.focus.window(), previous: previous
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

        let candidate = scan.focus.window(fallback: focusedWindow)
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
        shifts = shifts.filter { slides[$0.key] != nil }
        groups = scan.groups
        renderer.observe(scan.windows, visible: visible)
        screens = request.screens
        transitions.removeAll()
        return switchedDisplays
    }
}

// MARK: - Layout

private extension Desktop {
    func settleFocus(on display: CGDirectDisplayID?, current: CGWindowID?) -> FocusTarget? {
        guard let display, let area = screens[display], let current, current == focusedWindow else { return nil }

        let key = spaceKey(for: display)
        guard var strip = strips[key],
              let id = strip.settleFocus(
                  current: current, viewport: Int(area.viewport.width), available: renderer.canActivate
              ),
              let pid = renderer.owners[id] else { return nil }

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
        preset: CGWindowID? = nil,
        held: Bool = false,
        animated: Bool
    ) {
        guard let screen = screens[display] else { return }

        let interval = performance.beginInterval("Layout")
        defer { performance.endInterval("Layout", interval) }
        let area = screen.viewport
        guard area.width >= 64, area.height >= 64 else { return }

        let key = spaceKey(for: display)
        let previousOffsets = animated && preset == nil && resize == nil ? stripOffsets(for: display, key: key) : [:]
        let visible = orderedWindows(for: display, key: key)
        let target = moving.flatMap { id in renderer.placements[id].map { (id, Int($0.frame.midX - area.minX)) } }
        let strip = strips[key, default: Strip()].arrange(
            visible,
            focused: focused,
            viewport: Int(area.width),
            settings: settings,
            drag: target,
            resize: resize,
            constrainedWidth: { id, requested in
                renderer.placements[id]?.constrainedWidth(for: requested)
            },
            initialWidth: { initialWidth(of: $0, in: area) },
            retainMissing: existingWindows.contains
        )
        var slide = slides[display] ?? Slide(at: strip.scroll)
        let now = CACurrentMediaTime()
        let previous = transitions.removeValue(forKey: display)
        shifts.removeValue(forKey: display)
        let presetStart = animated ? preset.flatMap { renderer.targetFrame($0) }.map { Int($0.width.rounded()) } : nil
        let sharedDuration: TimeInterval? = if let preset, let presetStart {
            Slide.duration(for: max(abs(strip.scroll - slide.position), abs(strip.width(of: preset) - presetStart)))
        } else {
            nil
        }

        if !previousOffsets.isEmpty,
           let columnShifts = ColumnShifts(
               strip: strip, previousOffsets: previousOffsets, now: now,
               scrollDistance: abs(strip.scroll - slide.position)
           )
        {
            shifts[display] = columnShifts
            slide.aim(at: strip.scroll, now: now, animated: true, duration: columnShifts.duration)
        } else {
            slide.aim(at: strip.scroll, now: now, animated: animated && resize == nil, duration: sharedDuration)
        }
        slides[display] = slide

        if let preset, let presetStart {
            transitions[display] = ResizeTransition(
                preset: preset, strip: strip, start: presetStart, now: now,
                previous: previous, duration: sharedDuration
            )
        } else if animated, let resize {
            transitions[display] = ResizeTransition(resize: resize, strip: strip, now: now) { id in
                renderer.placements[id].map { Int($0.frame.width.rounded()) }
            }
        }
        render(
            display, offset: slide.position, excluding: held ? moving : nil,
            animationFrame: preset != nil && (animated || renderer.busy), applySizes: preset != nil
        )
    }

    func initialWidth(of id: CGWindowID, in area: CGRect) -> Int? {
        guard let frame = renderer.placements[id]?.frame, frame.height >= area.height - 16 else { return nil }

        return min(Int(area.width), Int(frame.width.rounded()))
    }

    func stripOffsets(for display: CGDirectDisplayID, key: SpaceKey) -> [CGWindowID: Int] {
        guard let strip = strips[key], !strip.order.isEmpty else { return [:] }

        let activeShifts = shifts[display]
        return Dictionary(uniqueKeysWithValues: strip.order.enumerated().map { index, id in
            (id, strip.leftEdge(at: index, scrollOffset: 0) + (activeShifts?.offset(for: id) ?? 0))
        })
    }

    func orderedWindows(for display: CGDirectDisplayID, key: SpaceKey) -> [CGWindowID] {
        let visible = groups[display] ?? []
        guard strips[key]?.order.isEmpty != false else { return visible }

        return visible.sorted { first, second in
            let left = renderer.placements[first]?.frame.minX ?? 0
            let right = renderer.placements[second]?.frame.minX ?? 0
            return left == right ? first < second : left < right
        }
    }

    func render(
        _ display: CGDirectDisplayID,
        offset: Int,
        excluding: CGWindowID? = nil,
        animationFrame: Bool = false, applySizes: Bool = false
    ) {
        guard let screen = screens[display], let strip = strips[spaceKey(for: display)] else { return }

        renderer.render(
            strip, on: screen, offset: offset, transition: transitions[display],
            shifts: shifts[display], excluding: excluding, animationFrame: animationFrame, applySizes: applySizes
        )
    }
}

private extension Desktop {
    struct Scan {
        var windows: [CGWindowID: AXUIElement] = [:]
        var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
        var minimized: Set<CGWindowID> = []
        var focus = FocusSample.unavailable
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

            if renderer.recovery.canScan(pid, now: now) {
                do {
                    if try scanApplication(
                        pid, visible, request: request, spaces: spaces, into: &scan
                    ) {
                        continue
                    }
                } catch {
                    renderer.timedOut(pid)
                }
            }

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
            try scan.focus.read { () throws(AXTimeout) in
                try app.element(kAXFocusedWindowAttribute)?.windowID()
            }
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
