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
    private let inventory = WindowInventoryReader()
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
    var discovery: WindowDiscovery?
    private var lastIdleSignature: IdleSignature?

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

    private func focusRing() -> FocusRing? {
        guard heldWindow == nil, let id = focusedWindow, let display = focusedDisplay,
              let area = screens[display], spaces.active[display]?.isFullscreen != true else { return nil }

        // Follow completed writes. A queued target can lead a slow application by several frames.
        if !renderer.isMoving(id), transitions[display] == nil {
            renderer.confirmResize(id) { currentWindowFrame(id) }
        }
        guard let placement = renderer.placements[id], placement.frame.intersects(area.viewport) else { return nil }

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

    /// A slow frontmost app must not block display ticks on Desktop.
    @concurrent
    private static func focusedWindowID(pid: pid_t) async -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        return try? app.element(kAXFocusedWindowAttribute)?.windowID()
    }

    /// Lightweight fast path for Cmd+Tab and intra-app focus changes. Queries only
    /// the frontmost app and slides immediately if its focused window is already tiled.
    func focusFrontmost(pid: pid_t, animated: Bool) async -> FocusUpdate {
        guard !Task.isCancelled, let id = await Self.focusedWindowID(pid: pid),
              !Task.isCancelled, !screens.isEmpty, heldWindow == nil, transitions.isEmpty,
              renderer.owners[id] == pid,
              let display = groups.first(where: { $0.value.contains(id) })?.key
        else { return .needsScan }

        let key = spaceKey(for: display)
        // App activation can beat the Space change notification.
        guard strips[key]?.order.contains(id) == true,
              DisplaySpaces.current(for: Array(screens.keys)) == spaces,
              !Task.isCancelled else { return .needsScan }

        if id != focusedWindow || slides[display]?.moving == true {
            lastIdleSignature = nil
            renderer.collectFrames()
            _ = focusWindow(id, on: display, key: key, animated: animated)
            submitFrames()
        }
        return .focused(Selection(
            display: display, target: nil, presentation: presentation(on: display),
            moving: motionDisplay != nil, ring: focusRing()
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
        guard spaces.active[display]?.isFullscreen != true else { return nil }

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
        submitFrames()
        return Selection(
            display: display, target: target, presentation: presentation(on: display),
            moving: motionDisplay != nil, ring: focusRing()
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
        let retry = renderer.recovery.takeFrameRetry(now: CACurrentMediaTime())
        for display in screens.keys {
            guard !Task.isCancelled, var slide = slides[display] else { continue }

            let key = spaceKey(for: display)

            let reconciled = transitions[display] == nil && strips[key]?.reconcileWidths { id, requested in
                renderer.placements[id]?.layoutWidth(for: requested, height: screens[display]?.viewport.height)
            } == true

            if reconciled, let offset = strips[key]?.scroll {
                slide = Slide(at: offset)
                shifts[display] = nil
            }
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
                let isDirect = direct.contains(display)
                strips[key]?.pan(by: delta, from: previous, direct: isDirect)

                if let target = strips[key]?.scroll {
                    slide.scroll(to: target, frameStart: frameStart, animated: animated && !isDirect)
                }
            }
            let wasMoving = slide.moving
            slide.advance(to: time, frameStart: frameStart)
            slides[display] = slide

            guard retry || reconciled || transitions[display] != nil || shifts[display] != nil
                || slide.position != previous
            else { continue }

            transitions[display]?.advance(to: time, frameStart: frameStart, animated: animated)
            shifts[display]?.advance(to: time, frameStart: frameStart, animated: animated)
            render(
                display, offset: slide.position, animationFrame: true,
                verifyPosition: wasMoving && !slide.moving
            )

            if transitions[display]?.moving == false { transitions[display] = nil }

            if shifts[display]?.moving == false { shifts[display] = nil }
        }
        submitFrames()
        return (motionDisplay != nil || renderer.recovery.hasFrameRetry, focusRing())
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
    func tile(_ request: ScanRequest, previous: SpaceScan?) async -> ScanResult? {
        guard !Task.isCancelled else { return nil }

        if let drag = request.drag, drag.held, !request.reason.isSwitching {
            return track(drag, request: request)
        }
        await finishMotion(cancelled: true)
        guard !Task.isCancelled else { return nil }
        guard renderer.prepareScan() else { return .retry(previous) }

        let screens = request.screens
        let start = CACurrentMediaTime()
        defer {
            let elapsed = CACurrentMediaTime() - start

            if elapsed > 0.1, !Task.isCancelled {
                log.notice("Desktop scan took \(elapsed) seconds")
            }
        }
        let displays = Array(screens.keys)
        guard let currentSpaces = DisplaySpaces.current(for: displays),
              currentSpaces.isComplete(comparedTo: spaces, displays: displays),
              let visible = await inventory.current(on: screens, rules: request.settings.applications),
              !Task.isCancelled, !renderer.busy
        else { return Task.isCancelled ? nil : .retry(nil) }

        // Never learn window constraints from scaled Mission Control previews.
        if visible.hasMissionControlBackdrop { return .missionControl }

        // A Space notification can arrive after the mouse-up that triggered the scan.
        let sameSpaces = spaces == currentSpaces
        let drag = sameSpaces && !request.reason.isSwitching ? request.drag : nil
        let moving = movingWindow(for: drag, in: visible.bounds)

        let idleSignature = request.signature(spaces: currentSpaces, inventory: visible)

        if canSkipIdleScan(request: request, drag: drag, previous: previous, signature: idleSignature) {
            return nil
        }

        let resize = drag.flatMap { drag in
            visible.bounds[drag.id].flatMap { drag.resize(to: $0) }
        }

        let canReuse = previous == nil && drag == nil && !renderer.recovery.hasPending && !recheck.isPending(at: start)
        let scan = await scanWindows(
            visible, request: request, spaces: currentSpaces, now: start,
            refreshPIDs: canReuse ? discovery?.refreshPIDs(for: idleSignature, reason: request.reason) : nil
        )
        guard !Task.isCancelled else { return nil }

        // A gesture can submit writes while the per-process scans are suspended.
        guard !renderer.busy else { return .retry(nil) }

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

    private func track(_ drag: Drag, request: ScanRequest) -> ScanResult? {
        guard drag.didDrag, request.screens == screens,
              let display = groups.first(where: { $0.value.contains(drag.id) })?.key,
              DisplaySpaces.current(for: Array(screens.keys)) == spaces,
              let frame = currentWindowFrame(drag.id),
              movingWindow(for: drag, in: [drag.id: frame]) != nil else { return nil }

        renderer.collectFrames()
        heldWindow = drag.id
        renderer.observeDrag(drag.id, frame: frame)
        layout(
            display,
            settings: request.settings,
            focused: focusedWindow,
            mode: .scan(moving: drag.id, resize: nil, revealFocus: false, switched: false),
            animated: request.animated
        )
        submitFrames()
        return .ready(Snapshot(
            presentation: presentation(on: display),
            fullscreenDisplays: spaces.fullscreenDisplays,
            motion: motionDisplay,
            target: nil,
            ring: nil
        ))
    }

    private func canSkipIdleScan(
        request: ScanRequest,
        drag: Drag?,
        previous: SpaceScan?,
        signature: IdleSignature
    ) -> Bool {
        // Focus and AX window lists can change without any WindowServer geometry change.
        request.reason.canSkipUnchanged && drag == nil && request.scrolled == nil && previous == nil
            && motionDisplay == nil && !renderer.recovery.hasPending && signature == lastIdleSignature
            && renderer.nextSettlement == nil && !recheck.isPending(at: CACurrentMediaTime())
    }

    private func applyScan(_ scan: Scan, context: ScanApplyContext) -> Snapshot {
        let request = context.request
        let spacesChanged = spaces != context.spaces
        let switchedDisplays = commit(scan, visible: context.visible, spaces: context.spaces, request: request)
        discovery = WindowDiscovery(signature: context.idleSignature, scan: scan)
        let tiledDrag = context.drag.map { isTiled($0.id) } == true
        let moving = tiledDrag ? context.moving : nil
        let resize = tiledDrag ? context.resize : nil
        heldWindow = context.drag?.held == true ? moving : nil
        for display in request.screens.keys where spaces.active[display]?.isFullscreen != true {
            layout(
                display,
                settings: request.settings,
                focused: focusedWindow,
                mode: .scan(
                    moving: moving,
                    resize: resize,
                    revealFocus: request.reason.isSwitching || switchedDisplays.contains(display),
                    switched: switchedDisplays.contains(display)
                ),
                animated: request.animated
            )
        }
        submitFrames()
        let target = settleFocus(on: request.scrolled, current: scan.focus.window())
        let activeDisplay = focusedDisplay ?? request.fallback
        let verifyingResize = groups.values.joined().contains { renderer.placements[$0]?.needsSizeCheck == true }
        let needsRecheck = scan.needsRecheck(
            frontmost: request.frontmost, visible: context.visible.owners, eligible: eligibleWindows
        )
        recheck.update(needsRecheck: needsRecheck, frontmost: request.frontmost, visible: context.visible.owners)
        // Record expected post-write bounds so our own AXMoved/AXResized echoes
        // don't trigger a redundant bounce-back scan once static writes finish.
        lastIdleSignature = !spacesChanged && !request.reason.isSwitching
            && !verifyingResize && !scan.incremental && context.drag == nil
            && animatingDisplay == nil && !renderer.recovery.hasPending
            ? context.expectedSignature(groups: groups, targetFrame: renderer.targetFrame)
            : nil
        var snapshot = context.snapshot(
            scan: scan, presentation: presentation(on: activeDisplay),
            motion: motionDisplay, target: target, ring: context.drag?.held == true ? nil : focusRing()
        )
        snapshot.settleAt = renderer.nextSettlement
        return snapshot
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
        let newIDs = discovery?.newWindows(in: scan, owners: visible.owners, spaces: spaces) ?? []
        existingWindows = visible.existing

        renderer.observe(scan.windows, visible: visible, newlyCreated: newIDs)
        renderer.enhancedApplications = scan.enhancedApplications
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
        eligibleWindows = eligibleWindows.filter { id, pid in
            visible.existing.contains(id) && (visible.owners[id] == nil || visible.owners[id] == pid)
        }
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

        let key = spaceKey(for: display)
        let previousScroll = strips[key]?.order.isEmpty == false ? strips[key]?.scroll : nil
        let previousOffsets = animated && !mode.switched && mode.preset == nil && mode.resize == nil
            ? stripOffsets(for: display, key: key) : [:]
        let visible = orderedWindows(for: display, key: key)
        let target = mode.moving.flatMap { id in renderer.placements[id].map { (id, Int($0.frame.midX - area.minX)) } }
        let strip = strips[key, default: Strip()].arrange(
            visible,
            focused: focused, revealFocus: mode.revealFocus,
            viewport: Int(area.width), settings: settings, drag: target, resize: mode.resize,
            constrainedWidth: { renderer.placements[$0]?.constrainedWidth(for: $1, height: area.height) },
            initialWidth: { renderer.placements[$0]?.initialWidth(in: area) },
            retainMissing: existingWindows.contains
        )
        var slide = slides[display] ?? Slide(at: previousScroll ?? strip.scroll)
        let now = CACurrentMediaTime()
        let previous = transitions.removeValue(forKey: display)
        let presetStart = animated
            ? mode.preset.flatMap { renderer.targetFrame($0) }.map { Int($0.width.rounded()) }
            : nil
        let sharedDuration = mode.preset.flatMap { preset in
            presetStart.map { start in
                Slide.duration(for: max(abs(strip.scroll - slide.position), abs(strip.width(of: preset) - start)))
            }
        }
        let drop = mode.moving.flatMap { id -> ColumnShifts.Drop? in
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
            at: strip.scroll, now: now,
            animated: animated && mode.resize == nil && (!mode.switched || previousScroll != nil),
            duration: shifts[display]?.duration ?? sharedDuration
        )
        slides[display] = slide

        if let preset = mode.preset, let presetStart {
            transitions[display] = ResizeTransition(
                preset: preset, strip: strip, start: presetStart, now: now,
                previous: previous, duration: sharedDuration
            )
        } else if animated, let resize = mode.resize {
            transitions[display] = ResizeTransition(resize: resize, strip: strip, now: now) { id in
                renderer.placements[id].map { Int($0.frame.width.rounded()) }
            }
        }
        render(
            display, offset: slide.position,
            animationFrame: mode.preset != nil && (animated || renderer.busy), applySizes: mode.preset != nil
        )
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
        animationFrame: Bool = false, applySizes: Bool = false, verifyPosition: Bool = false
    ) {
        guard let screen = screens[display], let strip = strips[spaceKey(for: display)] else { return }

        renderer.render(
            strip, on: screen, offset: offset, transition: transitions[display],
            shifts: shifts[display], excluding: heldWindow, animationFrame: animationFrame, applySizes: applySizes,
            verifyPosition: verifyPosition
        )
    }
}
