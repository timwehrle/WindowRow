import AppKit
import ApplicationServices
import Observation
import os
import QuartzCore

@MainActor
@Observable
final class WindowManager {
    enum State: Equatable {
        case setup
        case starting
        case running
        case paused
        case failed(String)
    }

    let indicator = StripIndicator()
    private(set) var state = State.setup
    private(set) var settings = Settings()
    private(set) var scrollEnabled = false

    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var windowCheck: Task<Void, Never>?
    @ObservationIgnored private let desktop = Desktop()
    @ObservationIgnored private let focusPanel = FocusPanel()
    @ObservationIgnored private var lastRing: FocusRing?
    @ObservationIgnored private var worker: (task: Task<Void, Never>, interruptible: Bool)?
    @ObservationIgnored private var pending = false

    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var navigation: Task<Void, Never>?
    @ObservationIgnored private var switchingSpace = false
    @ObservationIgnored private let focus = WindowFocus()
    @ObservationIgnored private let observer = FocusObserver()
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var focusRequests = FocusCoordinator()
    @ObservationIgnored private var scrolled: CGDirectDisplayID?
    @ObservationIgnored private var actions: [WindowAction] = []
    @ObservationIgnored private var scrollDisplay: CGDirectDisplayID?
    @ObservationIgnored private var gesture = ScrollGesture()
    @ObservationIgnored private var direct: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var lastScroll = 0.0
    @ObservationIgnored private var areas: [CGDirectDisplayID: DisplayArea] = [:]
    @ObservationIgnored private var deltas: [CGDirectDisplayID: Int] = [:]

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var drag: Drag?
    @ObservationIgnored private var lastUpdate = 0.0

    @ObservationIgnored private let trusted: () -> Bool
    @ObservationIgnored private let refresh: ((Double) -> Void)?

    init(
        trusted: @escaping () -> Bool = AXIsProcessTrusted,
        refresh: ((Double) -> Void)? = nil
    ) {
        self.trusted = trusted
        self.refresh = refresh
    }

    var hasAccess: Bool { trusted() }

    func start() async {
        guard state != .running, state != .starting else { return }
        guard hasAccess else {
            state = .setup
            return
        }
        guard windowIDsAvailable() else {
            state = .failed("Window identification is unavailable on this version of macOS.")
            return
        }

        state = .starting
        do {
            settings = try await Settings.load()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        if refresh == nil {
            scrollEnabled = WindowInput.start(
                shortcuts: settings.shortcuts,
                scrollModifier: settings.scrollModifier,
                onAction: { [weak self] action in
                    self?.perform(action) ?? false
                },
                onScroll: { [weak self] point, sample in
                    self?.scroll(at: point, sample: sample) ?? false
                }
            )
            monitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                self?.handleMouse(event)
            }
        }

        state = .running
        update()
        guard state == .running else { return }

        startPolling()
    }

    func applySettings(_ updated: Settings, persist: Bool = true) throws {
        let previous = settings

        if persist {
            try updated.save()
        }
        guard updated != previous else { return }

        let intervalChanged = updated.interval != previous.interval
        let focusChanged = updated.focus != previous.focus
        let inputChanged = updated.shortcuts != previous.shortcuts || updated.scrollModifier != previous.scrollModifier
        let layoutChanged = updated.changesLayout(from: previous)

        if previous.freeScrolling != updated.freeScrolling {
            focusRequests = FocusCoordinator()
            gesture = ScrollGesture()
            scrolled = nil
            deltas.removeAll()
            direct.removeAll()
        }
        settings = updated

        if state == .paused, inputChanged, refresh == nil {
            configurePausedShortcutTap()
            return
        }
        guard state == .running else { return }

        if intervalChanged {
            startPolling()
        }

        if inputChanged, refresh == nil {
            WindowInput.update(shortcuts: updated.shortcuts, scrollModifier: updated.scrollModifier)
        }

        if focusChanged, !layoutChanged {
            focusPanel.apply(lastRing, settings: updated.focus)
        }

        if layoutChanged {
            update()
        }
    }

    private func configurePausedShortcutTap() {
        guard let pausedShortcuts = settings.shortcuts.whilePaused else {
            WindowInput.stop()
            return
        }

        _ = WindowInput.start(
            shortcuts: pausedShortcuts,
            scrollModifier: .none,
            interceptScroll: false,
            onAction: { [weak self] action in
                self?.perform(action) ?? false
            }
        )
    }

    private func startPolling() {
        polling?.cancel()
        let interval = settings.interval
        // Recover from missed notifications and apps without AX observer support.
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(interval))
                } catch { return }
                guard let self, !Task.isCancelled else { return }

                // An unchanged desktop can skip the scan even while an app is still launching.
                if !switchingSpace { indicator.retryMissingIcons() }
                refreshIfIdle()
            }
        }
    }

    private func requestFocus(_ target: FocusTarget) {
        activation?.cancel()
        activation = nil
        focusRequests.select(target)
    }

    private func settleNavigation() {
        guard navigation == nil, displayLink == nil else { return }
        guard let target = focusRequests.takeTarget() else {
            refreshIfIdle()
            return
        }

        performance.emitEvent("Focus activation", "window \(target.id)")
        activation = Task { [weak self, focus] in
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            await focus.activate(target, frontmost: pid)
            guard let self, !Task.isCancelled else { return }

            activation = nil
            refreshIfIdle()
        }
    }

    @discardableResult
    private func perform(_ action: WindowAction, on display: CGDirectDisplayID? = nil) -> Bool {
        if action == .togglePause {
            return togglePause()
        }
        guard state == .running, !switchingSpace, drag == nil, !areas.isEmpty,
              let fallback = NSScreen.main?.displayID ?? areas.keys.first
        else { return false }

        scrolled = nil
        lastScroll = 0

        if scrollDisplay != display {
            actions.removeAll()
            scrollDisplay = display
        }
        action.enqueue(in: &actions)
        guard navigation == nil else { return true }

        // A release scan owns the final drag geometry. Let it commit before
        // applying a shortcut that depends on the new widths.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
        }
        let scan = worker?.task
        pending = false
        deltas.removeAll()
        direct.removeAll()
        navigation = Task { [weak self] in
            await scan?.value
            await self?.drainActions(fallback: fallback)
        }
        return true
    }

    private func togglePause() -> Bool {
        if state == .running {
            pause()
            return true
        }

        if state == .paused {
            Task { await start() }
            return true
        }
        return false
    }

    private func drainActions(fallback: CGDirectDisplayID) async {
        while !actions.isEmpty, !Task.isCancelled {
            let next = actions.removeFirst()

            if next == .toggleFloating {
                // Read the actual focused window, including windows outside the strip.
                if let snapshot = await scan(drag: nil, settled: nil, toggleFloating: true), !Task.isCancelled {
                    apply(snapshot, settled: nil)
                }
                continue
            }
            let selection = await desktop.perform(
                next,
                scrollDisplay: scrollDisplay,
                fallback: fallback,
                animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                settings: settings
            )
            guard !Task.isCancelled else { return }

            if let selection {
                if selection.moving || displayLink != nil {
                    lastRing = nil
                    focusPanel.clear()
                    startFrames(on: selection.display)
                } else {
                    lastRing = selection.ring
                    focusPanel.apply(selection.ring, settings: settings.focus)
                }

                if let target = selection.target { requestFocus(target) }
                indicator.refresh(selection.presentation)
            }
        }
        navigation = nil
        settleNavigation()
    }
}

// MARK: - Scrolling

extension WindowManager {
    private func scroll(at point: CGPoint, sample: ScrollGesture.Sample) -> Bool {
        guard state == .running, !switchingSpace, drag == nil,
              let display = areas.first(where: { $0.value.bounds.contains(point) })?.key
        else { return false }

        if !settings.freeScrolling {
            let step = gesture.focusStep(sample)

            if step != 0 {
                perform(.focus(step), on: display)
            }
            return true
        }

        let amount = gesture.delta(sample)
        guard amount != 0 else { return true }

        // The last frame requests a fresh scan. Yield an in-progress poll
        // before it makes more synchronous AX queries ahead of the gesture.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
            pending = false
        }
        deltas[display, default: 0] += amount

        if sample.precise {
            direct.insert(display)
        }
        scrolled = display
        lastScroll = CACurrentMediaTime()
        focusPanel.clear()
        startFrames(on: display)
        return true
    }

    static func frameRate(for maximumFPS: Int) -> CAFrameRateRange {
        // Let faster fixed-refresh displays choose a supported cadence above 120.
        let maximum = Float(maximumFPS)
        let target = min(120, maximum)
        return CAFrameRateRange(minimum: target, maximum: maximum, preferred: target)
    }

    private func startFrames(on display: CGDirectDisplayID) {
        guard displayLink == nil,
              let screen = NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.main
        else { return }

        let link = screen.displayLink(target: self, selector: #selector(drawFrame(_:)))
        link.preferredFrameRateRange = Self.frameRate(for: screen.maximumFramesPerSecond)
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func drawFrame(_ link: CADisplayLink) {
        // Coalesce input while Desktop prepares the next batch of frame targets.
        guard frameTask == nil else {
            performance.emitEvent("Skipped display tick")
            return
        }

        let frameStart = link.timestamp
        let time = link.targetTimestamp
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        frameTask = Task { [weak self, desktop, deltas, direct] in
            let frame = await desktop.advance(
                deltas: deltas,
                direct: direct,
                frameStart: frameStart,
                time: time,
                animated: animated
            )
            guard let self, !Task.isCancelled else { return }

            frameTask = nil
            guard !frame.moving, self.deltas.isEmpty, navigation == nil,
                  time - lastScroll > 0.1
            else { return }

            displayLink?.invalidate()
            displayLink = nil
            lastRing = frame.ring
            focusPanel.apply(frame.ring, settings: settings.focus)

            settleNavigation()
        }
        deltas.removeAll()
        direct.removeAll()
    }
}

// MARK: - Desktop updates

extension WindowManager {
    func focusChanged() {
        // A user switch takes precedence even while desktop.perform is suspended.
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier

        if state == .running {
            Task { [observer] in await observer.observe(frontmost) }
        }

        if focusRequests.shouldYield(to: frontmost, navigating: navigation != nil)
            || (scrolled != nil && displayLink != nil)
        {
            cancelWork()
        }
        scrolled = nil
        refreshIfIdle()
    }

    func windowsChanged() {
        refreshIfIdle()
        scheduleWindowCheck()
    }

    private func scheduleWindowCheck() {
        windowCheck?.cancel()
        windowCheck = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch { return }
            guard let self, !Task.isCancelled else { return }

            windowCheck = nil
            refreshIfIdle()
        }
    }

    private func refreshIfIdle() {
        // Switching apps via a shortcut emits activation notifications. The final
        // animation frame already requests a scan, so avoid blocking it with another.
        if displayLink == nil, navigation == nil {
            update(interruptible: true)
        }
    }

    func spaceChanged() {
        guard state == .running else { return }

        focusPanel.clear()
        cancelWork()
        drag = nil
        switchingSpace = true
        update()
    }

    func desktopChanged() {
        focusPanel.clear()
        cancelWork()
        switchingSpace = false
        drag = nil
        areas.removeAll()
        update()
    }

    func update(interruptible: Bool = false) {
        guard state == .running else { return }
        guard hasAccess else {
            pause()
            state = .setup
            return
        }
        guard navigation == nil, activation == nil else { return }

        if let refresh {
            return refresh(Double(settings.padding))
        }

        if NSEvent.pressedMouseButtons & 1 == 0 {
            drag?.held = false
        }

        // Coalesce bursts into one fresh snapshot after the current pass.
        guard worker == nil else {
            pending = true
            return
        }

        areas = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
        guard !areas.isEmpty else { return }

        let settled = displayLink == nil ? scrolled : nil
        let task = Task { [weak self, drag] in
            guard let self else { return }

            let snapshot = await scan(drag: drag, settled: settled)
            guard !Task.isCancelled else { return }

            if let snapshot {
                apply(snapshot, settled: settled)
            }
            worker = nil

            if pending {
                pending = false
                update()
            }
        }

        worker = (task, interruptible && drag == nil)

        if drag?.held == false {
            drag = nil
        }
    }

    private func apply(_ snapshot: Desktop.Snapshot, settled: CGDirectDisplayID?) {
        focusRequests.didScan()

        if let display = snapshot.motion {
            lastRing = nil
            focusPanel.clear()
            startFrames(on: display)
        } else {
            lastRing = snapshot.ring
            focusPanel.apply(snapshot.ring, settings: settings.focus)
        }
        indicator.refresh(snapshot.presentation, switching: switchingSpace)
        switchingSpace = false
        finishScroll(on: settled, target: snapshot.target)
    }

    private func scan(
        drag: Drag?, settled: CGDirectDisplayID?, toggleFloating: Bool = false
    ) async -> Desktop.Snapshot? {
        var previous: SpaceScan?
        var observedPID: pid_t?
        let quickAttempts = 8
        var attempts = 0
        while !Task.isCancelled {
            let current = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
            areas = current.isEmpty ? areas : current
            guard let fallback = NSScreen.main?.displayID ?? areas.keys.min() else { return nil }

            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier

            if pid != observedPID {
                observedPID = pid
                Task { [observer] in await observer.observe(pid) }
            }
            let request = Desktop.ScanRequest(
                screens: areas, frontmost: pid, fallback: fallback, switching: switchingSpace,
                settings: settings, drag: drag, scrolled: settled, toggleFloating: toggleFloating,
                animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            )
            switch await desktop.tile(request, previous: previous) {
            case let .ready(snapshot): return snapshot
            case let .retry(sample):
                previous = sample
                attempts += 1
                // Keep a slow recovery scan alive during a switch even with a long poll interval.
                // Never enable navigation against the previous Space's windows.
                guard attempts < quickAttempts || switchingSpace else { return nil }
                guard hasAccess else {
                    pause()
                    state = .setup
                    return nil
                }

                do {
                    try await Task.sleep(for: .milliseconds(attempts < quickAttempts ? 80 : 500))
                } catch { return nil }
            case nil: return nil
            }
        }
        return nil
    }

    private func finishScroll(on display: CGDirectDisplayID?, target: FocusTarget?) {
        guard let display, display == scrolled, displayLink == nil else { return }

        scrolled = nil

        if let target {
            requestFocus(target)
            settleNavigation()
        }
    }

    private func handleMouse(_ event: NSEvent) {
        guard !switchingSpace else { return }

        switch event.type {
        case .leftMouseDown:
            cancelWork()
            drag = Drag.begin(at: event.timestamp, windowNumber: focusPanel.windowUnderPointer())
            lastUpdate = 0
        case .leftMouseUp where drag != nil:
            cancelWork()
            drag?.held = false
            update()
        case .leftMouseDragged where drag != nil && event.timestamp - lastUpdate >= 0.05:
            focusPanel.clear()
            drag?.didDrag = true
            lastUpdate = event.timestamp
            update()
        default: break
        }
    }

    private func cancelWork() {
        displayLink?.invalidate()
        displayLink = nil
        frameTask?.cancel()
        frameTask = nil
        activation?.cancel()
        activation = nil
        focusRequests = FocusCoordinator()
        scrolled = nil
        navigation?.cancel()
        navigation = nil
        actions.removeAll()
        scrollDisplay = nil
        gesture = ScrollGesture()
        direct.removeAll()
        deltas.removeAll()
        worker?.task.cancel()
        worker = nil
        pending = false
        windowCheck?.cancel()
        windowCheck = nil
    }

    func pause() {
        pause(keepToggleShortcut: true)
    }

    func shutdown() {
        pause(keepToggleShortcut: false)
    }

    private func pause(keepToggleShortcut: Bool) {
        guard state == .running else { return }

        Task { [observer] in await observer.observe(nil) }
        lastRing = nil
        focusPanel.clear()
        polling?.cancel()
        polling = nil
        switchingSpace = false
        cancelWork()

        if scrollEnabled {
            WindowInput.stop()
        }
        scrollEnabled = false

        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        drag = nil
        indicator.clear()
        state = .paused

        if keepToggleShortcut, refresh == nil {
            configurePausedShortcutTap()
        }
    }
}
