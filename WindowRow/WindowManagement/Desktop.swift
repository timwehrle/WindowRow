import AppKit
import ApplicationServices
import os
import QuartzCore

private let log = Logger(subsystem: "timwehrle.WindowRow", category: "Desktop")

/// Owns the window handles and serializes scans and frames off the UI thread.
actor Desktop {
    var strips: [SpaceKey: Strip] = [:]
    var renderer = WindowRenderer()
    var eligibleWindows: [CGWindowID: pid_t] = [:]
    var spaces = DisplaySpaces.empty
    private var recheck = RecheckBackoff()
    private var floating = FloatingWindows()
    private var existingWindows: Set<CGWindowID> = []
    private var heldWindow: CGWindowID?
    private var lastMove: TimeInterval?
    private var groups: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var screens: [CGDirectDisplayID: DisplayArea] = [:]

    private var slides: [CGDirectDisplayID: Slide] = [:]
    private var transitions: [CGDirectDisplayID: ResizeTransition] = [:]
    private var shifts: [CGDirectDisplayID: ColumnShifts] = [:]
    private var focusedWindow: CGWindowID?
    private var lastIdleSignature: IdleSignature?

    private struct IdleSignature: Equatable {
        let spaces: DisplaySpaces
        let bounds: [CGWindowID: CGRect]
        let owners: [CGWindowID: pid_t]
        let existing: Set<CGWindowID>
        let screens: [CGDirectDisplayID: DisplayArea]
        let frontmost: pid_t?
        let settings: Settings
    }

    private var animatingDisplay: CGDirectDisplayID? {
        transitions.keys.first
            ?? shifts.first { $0.value.moving }?.key
            ?? slides.first { $0.value.moving }?.key
    }

    private var motionDisplay: CGDirectDisplayID? {
        animatingDisplay ?? (renderer.busy ? screens.keys.first : nil)
    }

    private var focusedDisplay: CGDirectDisplayID? {
        focusedWindow.flatMap { id in groups.first { $0.value.contains(id) }?.key }
    }

    private func isTiled(_ id: CGWindowID) -> Bool {
        groups.values.contains { $0.contains(id) }
    }

    private func settledFocusRing() -> FocusRing? {
        guard heldWindow == nil, animatingDisplay == nil, let id = focusedWindow,
              !renderer.isMoving(id) else { return nil }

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

    enum FocusUpdate {
        case focused(Selection)
        case needsScan
    }

    /// Lightweight fast path for Cmd+Tab and intra-app focus changes. Queries only
    /// the frontmost app and slides immediately if its focused window is already tiled.
    func focusFrontmost(pid: pid_t, animated: Bool) -> FocusUpdate {
        guard !Task.isCancelled, !screens.isEmpty, heldWindow == nil, transitions.isEmpty else { return .needsScan }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        guard let id = try? app.element(kAXFocusedWindowAttribute)?.windowID(),
              renderer.owners[id] == pid,
              let display = groups.first(where: { $0.value.contains(id) })?.key
        else { return .needsScan }

        let key = spaceKey(for: display)
        guard strips[key]?.order.contains(id) == true else { return .needsScan }

        if id != focusedWindow || slides[display]?.moving == true {
            lastIdleSignature = nil
            renderer.collectFrames()
            _ = focusWindow(id, on: display, key: key, animated: animated)
            renderer.submitFrames()
        }
        return .focused(Selection(
            display: display, target: nil, presentation: presentation(on: display),
            moving: motionDisplay != nil, ring: settledFocusRing()
        ))
    }

    func perform(
        _ action: WindowAction,
        scrollDisplay: CGDirectDisplayID?,
        fallback: CGDirectDisplayID,
        animated: Bool,
        settings: Settings
    ) -> Selection? {
        guard !Task.isCancelled else { return nil }

        lastIdleSignature = nil
        renderer.collectFrames()
        let focusedDisplay = focusedDisplay
        let display = scrollDisplay ?? focusedDisplay ?? fallback
        let current = display == focusedDisplay ? focusedWindow : nil
        let key = spaceKey(for: display)
        let target: FocusTarget?
        switch action {
        case let .focus(steps):
            guard let strip = strips[key],
                  let id = strip.neighbor(
                      of: current, steps: steps, wrapping: scrollDisplay == nil, available: renderer.canActivate
                  ) else { return nil }

            target = focusWindow(id, on: display, key: key, animated: animated)
        case let .focusEdge(edge):
            guard let strip = strips[key],
                  let id = strip.edge(first: edge == .first, available: renderer.canActivate)
            else { return nil }

            target = focusWindow(id, on: display, key: key, animated: animated)
        case let .move(delta):
            guard let id = current, performMove(id, by: delta, on: display, key: key, animated: animated)
            else { return nil }

            target = nil
        case let .width(steps):
            // Keep cycling the requested width while a busy app waits for its
            // next scan. render still gates all writes on window recovery.
            guard let id = current else { return nil }

            for step in steps {
                strips[key]?.cycleWidth(of: id, increasing: step == .increase, settings: settings)
            }
            target = nil
            layout(display, settings: settings, focused: id, mode: .preset(id), animated: animated)
        case .toggleFullWidth:
            guard let id = current else { return nil }

            strips[key]?.toggleFullWidth(of: id)
            target = nil
            layout(display, settings: settings, focused: id, mode: .preset(id), animated: animated)
        case .center:
            guard let id = current, performCenter(id, on: display, key: key, animated: animated)
            else { return nil }

            target = nil
        case .toggleFloating, .togglePause:
            return nil
        }
        renderer.submitFrames()
        return Selection(
            display: display, target: target, presentation: presentation(on: display),
            moving: motionDisplay != nil, ring: settledFocusRing()
        )
    }

    private func focusWindow(
        _ id: CGWindowID,
        on display: CGDirectDisplayID,
        key: SpaceKey,
        animated: Bool
    ) -> FocusTarget? {
        guard var strip = strips[key], var slide = slides[display],
              let pid = renderer.owners[id], !Task.isCancelled
        else { return nil }

        performance.emitEvent("Focus requested", "window \(id)")
        focusedWindow = id
        strip.select(id, from: slide.position)
        strips[key] = strip

        // Focus changes need no size writes and must not interrupt a resize.
        let previous = slide.position
        slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
        slides[display] = slide

        if slide.position != previous {
            render(display, offset: slide.position, animationFrame: true)
        }
        return FocusTarget(id: id, pid: pid)
    }

    private func performMove(
        _ id: CGWindowID,
        by delta: Int,
        on display: CGDirectDisplayID,
        key: SpaceKey,
        animated: Bool
    ) -> Bool {
        guard var strip = strips[key], var slide = slides[display] else { return false }

        let previousOffsets = animated ? stripOffsets(for: display, key: key) : [:]
        guard strip.move(id, by: delta) else { return false }

        strips[key] = strip
        let now = CACurrentMediaTime()
        transitions.removeValue(forKey: display)
        shifts[display] = ColumnShifts(
            strip: strip, previousOffsets: previousOffsets, now: now,
            scrollDistance: abs(strip.scroll - slide.position)
        )
        slide.aim(at: strip.scroll, now: now, animated: animated, duration: shifts[display]?.duration)
        slides[display] = slide
        render(display, offset: slide.position, animationFrame: true)
        return true
    }

    private func performCenter(
        _ id: CGWindowID,
        on display: CGDirectDisplayID,
        key: SpaceKey,
        animated: Bool
    ) -> Bool {
        guard var strip = strips[key], var slide = slides[display] else { return false }

        strip.center(id)
        strips[key] = strip
        let previous = slide.position
        slide.aim(at: strip.scroll, now: CACurrentMediaTime(), animated: animated)
        slides[display] = slide

        if slide.position != previous {
            render(display, offset: slide.position, animationFrame: true)
        }
        return true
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
        lastIdleSignature = nil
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
        case missionControl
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
        let reason: ScanReason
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
              let visible = WindowInventory.current(on: screens) else { return .retry(nil) }

        // Never learn window constraints from scaled Mission Control previews.
        if visible.hasMissionControlBackdrop { return .missionControl }

        // A Space notification can arrive after the mouse-up that triggered the scan.
        let sameSpaces = spaces == currentSpaces
        let drag = sameSpaces && !request.reason.isSwitching ? request.drag : nil
        let moving = movingWindow(for: drag, in: visible.bounds)

        let idleSignature = IdleSignature(
            spaces: currentSpaces,
            bounds: visible.bounds,
            owners: visible.owners,
            existing: visible.existing,
            screens: screens,
            frontmost: request.frontmost,
            settings: request.settings
        )

        if canSkipIdleScan(request: request, drag: drag, previous: previous, signature: idleSignature) {
            return nil
        }

        // Reorder moves live, but leave native resizes to the app until mouse-up.
        if let drag, drag.held, moving == nil || !isTiled(drag.id) {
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
        let context = ScanApplyContext(
            visible: visible, spaces: currentSpaces, request: request,
            drag: drag, moving: moving, resize: resize, idleSignature: idleSignature
        )
        return .ready(applyScan(scan, context: context))
    }

    private struct ScanApplyContext {
        let visible: WindowInventory
        let spaces: DisplaySpaces
        let request: ScanRequest
        let drag: Drag?
        let moving: CGWindowID?
        let resize: Strip.Resize?
        let idleSignature: IdleSignature
    }

    private func canSkipIdleScan(
        request: ScanRequest,
        drag: Drag?,
        previous: SpaceScan?,
        signature: IdleSignature
    ) -> Bool {
        // Focus and AX window lists can change without any WindowServer geometry change.
        request.reason.isPoll && drag == nil && request.scrolled == nil && previous == nil
            && motionDisplay == nil && !renderer.recovery.hasPending && signature == lastIdleSignature
            && !recheck.isPending(at: CACurrentMediaTime())
    }

    private func applyScan(_ scan: Scan, context: ScanApplyContext) -> Snapshot {
        let request = context.request
        let spacesChanged = spaces != context.spaces
        let switchedDisplays = commit(scan, visible: context.visible, spaces: context.spaces, request: request)
        let tiledDrag = context.drag.map { isTiled($0.id) } == true
        let moving = tiledDrag ? context.moving : nil
        let resize = tiledDrag ? context.resize : nil
        heldWindow = context.drag?.held == true ? moving : nil
        for display in request.screens.keys {
            layout(
                display,
                settings: request.settings,
                focused: focusedWindow,
                mode: .scan(
                    moving: moving,
                    resize: resize,
                    revealFocus: request.reason.isSwitching,
                    switched: switchedDisplays.contains(display)
                ),
                animated: request.animated
            )
        }
        let target = settleFocus(on: request.scrolled, current: scan.focus.window())
        let activeDisplay = focusedDisplay ?? request.fallback
        let verifyingResize = groups.values.joined().contains { renderer.placements[$0]?.needsSizeCheck == true }
        let needsRecheck = scan.needsRecheck(
            frontmost: request.frontmost, visible: context.visible.owners, eligible: eligibleWindows
        )
        recheck.update(needsRecheck: needsRecheck, frontmost: request.frontmost, visible: context.visible.owners)
        // A newly active Space can report its windows before AX exposes them.
        // Confirm once more on the next poll even if the visible frames stay unchanged.
        lastIdleSignature = !spacesChanged && !request.reason.isSwitching
            && !verifyingResize && context.drag == nil
            && motionDisplay == nil && !renderer.recovery.hasPending
            ? context.idleSignature
            : nil
        return Snapshot(
            presentation: presentation(on: activeDisplay),
            motion: motionDisplay,
            target: target,
            ring: context.drag?.held == true ? nil : settledFocusRing()
        )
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

        renderer.observe(scan.windows, visible: visible)
        groups = floating.tiledGroups(
            scan.groups, visible: visible, rules: visible.applicationRules(request.settings.applications),
            toggle: request.reason == .toggleFloating ? scan.focus.window() : nil,
            placements: renderer.placements,
            screens: request.screens,
            learnConstraints: !request.reason.isSwitching && switchedDisplays.isEmpty
        )
        let candidate = scan.focus.window(fallback: focusedWindow)
        let focused: CGWindowID? = candidate.flatMap { id in
            guard let frontmost = request.frontmost, visible.owners[id] == frontmost,
                  isTiled(id) else { return nil }

            return id
        }
        focusedWindow = focused
        slides = slides.filter {
            request.screens[$0.key] == screens[$0.key]
                && request.screens[$0.key] != nil
                && !switchedDisplays.contains($0.key)
        }
        shifts = shifts.filter { slides[$0.key] != nil }
        eligibleWindows = eligibleWindows.filter { visible.owners[$0.key] == $0.value }
        for id in scan.windows.keys {
            if let pid = visible.owners[id] {
                eligibleWindows[id] = pid
            }
        }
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

    func layout(
        _ display: CGDirectDisplayID,
        settings: Settings,
        focused: CGWindowID? = nil,
        mode: LayoutMode,
        animated: Bool
    ) {
        guard let screen = screens[display] else { return }

        let interval = performance.beginInterval("Layout")
        defer { performance.endInterval("Layout", interval) }
        let area = screen.viewport
        guard area.width >= 64, area.height >= 64 else { return }

        let moving = mode.moving
        let resize = mode.resize
        let preset = mode.preset
        let revealFocus = mode.revealFocus
        let switched = mode.switched

        let key = spaceKey(for: display)
        let previousScroll = strips[key]?.order.isEmpty == false ? strips[key]?.scroll : nil
        let previousOffsets = animated && !switched && preset == nil && resize == nil
            ? stripOffsets(for: display, key: key) : [:]
        let visible = orderedWindows(for: display, key: key)
        let target = moving.flatMap { id in renderer.placements[id].map { (id, Int($0.frame.midX - area.minX)) } }
        let strip = strips[key, default: Strip()].arrange(
            visible,
            focused: focused, revealFocus: revealFocus,
            viewport: Int(area.width), settings: settings, drag: target, resize: resize,
            constrainedWidth: { renderer.placements[$0]?.constrainedWidth(for: $1) },
            initialWidth: { initialWidth(of: $0, in: area) },
            retainMissing: existingWindows.contains
        )
        var slide = slides[display] ?? Slide(at: previousScroll ?? strip.scroll)
        let now = CACurrentMediaTime()
        let previous = transitions.removeValue(forKey: display)
        let presetStart = animated ? preset.flatMap { renderer.targetFrame($0) }.map { Int($0.width.rounded()) } : nil
        let sharedDuration: TimeInterval? = if let preset, let presetStart {
            Slide.duration(for: max(abs(strip.scroll - slide.position), abs(strip.width(of: preset) - presetStart)))
        } else {
            nil
        }

        let drop = moving.flatMap { id -> ColumnShifts.Drop? in
            guard animated, heldWindow == nil, strip.order.contains(id),
                  let frame = renderer.placements[id]?.frame else { return nil }

            return ColumnShifts.Drop(id: id, frame: frame, viewport: area, scroll: slide.position)
        }
        shifts[display] = ColumnShifts(
            strip: strip, previousOffsets: previousOffsets, now: now,
            scrollDistance: abs(strip.scroll - slide.position), previous: shifts[display],
            excluding: heldWindow, drop: drop
        )
        slide.aim(
            at: strip.scroll, now: now, animated: animated && resize == nil && (!switched || previousScroll != nil),
            duration: shifts[display]?.duration ?? sharedDuration
        )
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
            display, offset: slide.position,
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
        animationFrame: Bool = false, applySizes: Bool = false
    ) {
        guard let screen = screens[display], let strip = strips[spaceKey(for: display)] else { return }

        renderer.render(
            strip, on: screen, offset: offset, transition: transitions[display],
            shifts: shifts[display], excluding: heldWindow, animationFrame: animationFrame, applySizes: applySizes
        )
    }
}
