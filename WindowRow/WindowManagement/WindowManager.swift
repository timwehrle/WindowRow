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

    enum Transition { case none, space, missionControl }

    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var missionControlWatchdog: Task<Void, Never>?
    @ObservationIgnored private var focusLookup: Task<Void, Never>?
    @ObservationIgnored let desktop = Desktop()
    @ObservationIgnored let focusPanel = FocusPanel()
    @ObservationIgnored let input: any WindowInputManaging
    @ObservationIgnored private var worker: (task: Task<Void, Never>, interruptible: Bool)?
    @ObservationIgnored private var pending: ScanReason?

    @ObservationIgnored private lazy var frameLoop = FrameLoop(
        desktop: desktop,
        canSettle: { [weak self] in self?.navigation == nil },
        onFrame: { [weak self] ring in
            guard let self, let ring, ring != focusPanel.requested else { return }

            focusPanel.apply(ring, settings: settings.focus)
        },
        onSettled: { [weak self] ring in
            guard let self else { return }

            if ring != focusPanel.requested {
                focusPanel.apply(ring, settings: settings.focus)
            }
            settleNavigation()
        }
    )
    @ObservationIgnored private var navigation: Task<Void, Never>?
    @ObservationIgnored private var transition = Transition.none
    @ObservationIgnored private let missionControl = MissionControlObserver()
    @ObservationIgnored private let focus = WindowFocus()
    @ObservationIgnored private let observer = FocusObserver()
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var focusRequests = FocusCoordinator()
    @ObservationIgnored private var actions: [WindowAction] = []
    @ObservationIgnored private var scrollDisplay: CGDirectDisplayID?
    @ObservationIgnored private var areas: [CGDirectDisplayID: DisplayArea] = [:]

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var drag: Drag?
    @ObservationIgnored private var lastUpdate = 0.0

    @ObservationIgnored private let trusted: () -> Bool
    @ObservationIgnored private let refresh: ((Double) -> Void)?
    @ObservationIgnored private let frontmostPID: () -> pid_t?
    @ObservationIgnored private let missionControlActive: @Sendable ([CGDirectDisplayID: DisplayArea]) -> Bool?
    @ObservationIgnored private let missionControlCheckInterval: Duration

    init(
        trusted: @escaping () -> Bool = AXIsProcessTrusted,
        refresh: ((Double) -> Void)? = nil,
        frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        missionControlActive: @escaping @Sendable ([CGDirectDisplayID: DisplayArea]) -> Bool?
            = MissionControlObserver.isOverlayVisible(on:),
        missionControlCheckInterval: Duration = .milliseconds(500),
        input: any WindowInputManaging? = nil
    ) {
        self.trusted = trusted
        self.refresh = refresh
        self.frontmostPID = frontmostPID
        self.missionControlActive = missionControlActive
        self.missionControlCheckInterval = missionControlCheckInterval
        self.input = input ?? (refresh == nil ? WindowInput() : DisabledWindowInput())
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

        scrollEnabled = input.start(
            shortcuts: settings.shortcuts,
            scrollModifier: settings.scrollModifier,
            onAction: { [weak self] action in
                self?.perform(action) ?? false
            },
            onScroll: { [weak self] point, sample in
                self?.scroll(at: point, sample: sample) ?? false
            }
        )

        if refresh == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                self?.handleMouse(event)
            }
            missionControl.start(
                onEnter: { [weak self] in self?.missionControlEntered() },
                onExit: { [weak self] in self?.missionControlExited() }
            )
            let pids = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
            Task { [observer] in await observer.observeAll(pids) }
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
            frameLoop.resetScrolling()
        }
        settings = updated

        if state == .paused, inputChanged {
            configurePausedShortcutTap()
            return
        }
        guard state == .running else { return }

        if intervalChanged {
            startPolling()
        }

        if inputChanged {
            input.update(shortcuts: updated.shortcuts, scrollModifier: updated.scrollModifier)
        }

        if focusChanged, !layoutChanged {
            if let ring = focusPanel.requested {
                focusPanel.apply(ring, settings: updated.focus)
            } else if updated.focus.style == .border, updated.focus.opacity > 0 {
                refreshIfIdle(reason: .focusChanged)
            }
        }

        if layoutChanged {
            update()
        }
    }

    private func configurePausedShortcutTap() {
        guard let pausedShortcuts = settings.shortcuts.whilePaused else {
            input.stop()
            return
        }

        _ = input.start(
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
                if transition == .none {
                    indicator.retryMissingIcons()
                    refreshIfIdle(reason: .poll)
                }
            }
        }
    }

    private func requestFocus(_ target: FocusTarget) {
        activation?.cancel()
        activation = nil
        focusRequests.select(target)
    }

    func settleNavigation() {
        guard navigation == nil, !frameLoop.isRunning else { return }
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

            if let ring = focusPanel.current, ring.id == target.id { focusPanel.apply(ring, settings: settings.focus) }
            refreshIfIdle()
        }
    }

    private var fallbackDisplay: CGDirectDisplayID? {
        NSScreen.main?.displayID ?? areas.keys.min()
    }

    @discardableResult
    func perform(_ action: WindowAction, on display: CGDirectDisplayID? = nil) -> Bool {
        if action == .togglePause {
            return togglePause()
        }
        guard state == .running, transition == .none, drag == nil, !areas.isEmpty,
              let fallback = fallbackDisplay
        else { return false }

        frameLoop.clearScrollTarget()

        if scrollDisplay != display {
            actions.removeAll()
            scrollDisplay = display
        }
        action.enqueue(in: &actions)
        guard navigation == nil else { return true }

        // A release scan owns the final drag geometry, and an in-flight focus
        // lookup owns the newly activated window. Let both commit first.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
        }
        let scan = worker?.task
        let lookup = focusLookup
        pending = nil
        frameLoop.clearPendingDeltas()
        navigation = Task { [weak self] in
            await scan?.value
            await lookup?.value
            await self?.drainActions(fallback: fallback)
        }
        return true
    }

    func scroll(at point: CGPoint, sample: ScrollGesture.Sample) -> Bool {
        guard state == .running, transition == .none, drag == nil,
              let display = areas.first(where: { $0.value.bounds.contains(point) })?.key
        else { return false }

        if !settings.freeScrolling {
            let step = frameLoop.focusStep(sample)

            if step != 0 {
                perform(.focus(step), on: display)
            }
            return true
        }

        let amount = frameLoop.scrollDelta(sample)
        guard amount != 0 else { return true }

        // The last frame requests a fresh scan. Yield an in-progress poll
        // before it makes more synchronous AX queries ahead of the gesture.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
            pending = nil
        }
        focusLookup?.cancel()
        focusLookup = nil
        focusPanel.clear()
        frameLoop.enqueueScroll(amount: amount, on: display, direct: sample.precise)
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
                if let snapshot = await scan(drag: nil, settled: nil, reason: .toggleFloating), !Task.isCancelled {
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
                applySelection(selection)
            }
        }
        navigation = nil
        settleNavigation()
    }
}

// MARK: - Desktop updates

extension WindowManager {
    func focusChanged(pid: pid_t? = nil) {
        let frontmost = frontmostPID()

        // Ignore background apps changing their internal focused window.
        if let pid, let frontmost, pid != frontmost { return }

        if state == .running {
            Task { [observer] in await observer.observe(frontmost) }
        }

        if focusRequests.shouldYield(to: frontmost, navigating: navigation != nil)
            || frameLoop.isScrolling
        {
            cancelWork()
        }
        frameLoop.clearScrolledDisplay()
        guard state == .running, transition == .none else { return }

        if refresh == nil, drag == nil, navigation == nil, worker == nil, let frontmost {
            // Coalesce duplicate activation + AX focus notifications into one fast lookup
            // and allow retargeting an ongoing focus slide without a full desktop scan.
            focusLookup?.cancel()
            let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            focusLookup = Task { [weak self] in
                guard let self else { return }

                let result = await desktop.focusFrontmost(pid: frontmost, animated: animated)
                guard !Task.isCancelled else { return }

                focusLookup = nil
                switch result {
                case let .focused(selection):
                    applySelection(selection)
                case .needsScan:
                    refreshIfIdle(reason: .focusChanged)
                    return
                }
                drainPending()
            }
            return
        }
        refreshIfIdle(reason: .focusChanged)
    }

    func applicationLaunched(_ pid: pid_t) {
        if state == .running { Task { [observer] in await observer.observe(pid) } }
    }

    func applicationTerminated(_ pid: pid_t) {
        Task { [observer] in await observer.remove(pid) }
    }

    func windowsChanged() { refreshIfIdle(reason: .windowsChanged) }

    private func refreshIfIdle(reason: ScanReason = .windowsChanged) {
        // Switching apps via a shortcut emits activation notifications. The final
        // animation frame already requests a scan, so avoid blocking it with another.
        if !frameLoop.isRunning, navigation == nil { update(reason: reason) }
    }

    func missionControlEntered() {
        guard state == .running, transition != .missionControl else { return }

        beginTransition(.missionControl)
        startMissionControlWatchdog()
    }

    func missionControlExited() {
        guard state == .running, transition == .missionControl else { return }

        missionControlWatchdog?.cancel()
        missionControlWatchdog = nil
        beginTransition(.space)
    }

    func spaceChanged() {
        if state == .running, transition != .missionControl { beginTransition(.space) }
    }

    func desktopChanged() {
        guard state == .running else { return }

        areas.removeAll()

        if transition != .missionControl { beginTransition(.space) }
    }

    private func beginTransition(_ next: Transition) {
        focusPanel.beginTransition()
        cancelWork()
        drag = nil
        transition = next

        if next == .space { update(reason: .spaceChanged) }
    }

    private func startMissionControlWatchdog() {
        missionControlWatchdog?.cancel()
        missionControlWatchdog = Task { [weak self, missionControlCheckInterval, missionControlActive] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: missionControlCheckInterval)
                } catch { return }
                guard let self, !Task.isCancelled, transition == .missionControl else { return }

                let current = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
                let screens = current.isEmpty ? areas : current
                let active = await Task.detached(priority: .utility) { missionControlActive(screens) }.value
                guard !Task.isCancelled, transition == .missionControl else { return }

                if active == false {
                    missionControlExited()
                    return
                }
            }
        }
    }

    func update(reason: ScanReason = .windowsChanged) {
        guard state == .running, transition != .missionControl else { return }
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

        // Coalesce bursts, preserving the highest-priority intent.
        // Discard a redundant poll while a scan or focus lookup is already running.
        guard worker == nil, focusLookup == nil else {
            if !reason.isPoll {
                pending = pending.map { $0.merged(with: reason) } ?? reason
            }
            return
        }

        let effectiveReason = pending.map { $0.merged(with: reason) } ?? reason
        pending = nil
        areas = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
        guard !areas.isEmpty else { return }

        let settled = frameLoop.settledScrollDisplay
        let task = Task { [weak self, drag] in
            guard let self else { return }

            let snapshot = await scan(drag: drag, settled: settled, reason: effectiveReason)
            guard !Task.isCancelled else { return }

            if let snapshot {
                apply(snapshot, settled: settled)
            }
            worker = nil
            drainPending()
        }

        worker = (task, effectiveReason.isInterruptible && drag == nil)

        if drag?.held == false {
            drag = nil
        }
    }

    private func drainPending() {
        // Defer structural scans until an active animation settles; the final
        // animation frame already requests reconciliation.
        guard let next = pending, next.isSwitching || (!frameLoop.isRunning && navigation == nil) else { return }

        pending = nil
        update(reason: next)
    }

    private func applySelection(_ selection: Desktop.Selection) {
        if selection.moving || frameLoop.isRunning {
            focusPanel.clear()
            frameLoop.start(on: selection.display)
        } else {
            focusPanel.apply(selection.ring, settings: settings.focus)
        }

        if let target = selection.target { requestFocus(target) }
        indicator.refresh(selection.presentation)
    }

    private func apply(_ snapshot: Desktop.Snapshot, settled: CGDirectDisplayID?) {
        focusRequests.didScan()

        if let display = snapshot.motion {
            focusPanel.clear()
            frameLoop.start(on: display)
        } else {
            focusPanel.apply(snapshot.ring, settings: settings.focus)
        }
        indicator.refresh(snapshot.presentation, switching: transition == .space)
        transition = .none
        finishScroll(on: settled, target: snapshot.target)
    }

    private func scan(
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
                animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        guard frameLoop.consumeScrolledDisplay(display) else { return }

        if let target {
            requestFocus(target)
            settleNavigation()
        }
    }

    private func handleMouse(_ event: NSEvent) {
        guard transition == .none else { return }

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
        frameLoop.cancel()
        activation?.cancel()
        activation = nil
        focusRequests = FocusCoordinator()
        navigation?.cancel()
        navigation = nil
        actions.removeAll()
        scrollDisplay = nil
        worker?.task.cancel()
        worker = nil
        focusLookup?.cancel()
        focusLookup = nil
        pending = nil
    }

    func pause() { pause(keepToggleShortcut: true) }
    func shutdown() { pause(keepToggleShortcut: false) }

    private func pause(keepToggleShortcut: Bool) {
        guard state == .running else { return }

        missionControl.stop()
        missionControlWatchdog?.cancel()
        missionControlWatchdog = nil
        Task { [observer] in await observer.stopAll() }
        focusPanel.clear()
        polling?.cancel()
        polling = nil
        transition = .none
        cancelWork()

        if scrollEnabled {
            input.stop()
        }
        scrollEnabled = false

        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        drag = nil
        indicator.clear()
        state = .paused

        if keepToggleShortcut {
            configurePausedShortcutTap()
        }
    }
}
