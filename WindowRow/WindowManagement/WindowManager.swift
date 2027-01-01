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

    @ObservationIgnored var settlement: Task<Void, Never>?
    @ObservationIgnored var creationRetries: [pid_t: Task<Void, Never>] = [:]
    @ObservationIgnored var desktopChangeSettle: Task<Void, Never>?
    @ObservationIgnored var recoveryTask: Task<Void, Never>?
    @ObservationIgnored var terminating = false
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
            guard let self, ring != focusPanel.requested else { return }

            focusPanel.apply(ring, settings: settings.focus)
        },
        onSettled: { [weak self] reconcile in
            if reconcile { self?.settleNavigation() } else { self?.drainPending() }
        }
    )
    @ObservationIgnored private var navigation: Task<Void, Never>?
    @ObservationIgnored private(set) var transition = Transition.none { didSet { syncRouting() } }
    @ObservationIgnored private let missionControl = MissionControlObserver()
    @ObservationIgnored private let focus = WindowFocus()
    @ObservationIgnored let observer = FocusObserver()
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var focusRequests = FocusCoordinator()
    @ObservationIgnored private var fullscreenDisplays: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var deferredActions: [WindowAction] = []
    @ObservationIgnored private var actions: [WindowAction] = []
    @ObservationIgnored private var scrollDisplay: CGDirectDisplayID?
    @ObservationIgnored var areas: [CGDirectDisplayID: DisplayArea] = [:] {
        didSet { if oldValue != areas { syncRouting() } }
    }

    private func syncRouting() {
        let available = !dragMonitor.isHolding && !areas.isEmpty && transition == .none
        let scrollAreas = areas.compactMap { fullscreenDisplays.contains($0.key) ? nil : $0.value.bounds }
        input.setRouting(
            shortcuts: transition == .space || (available && !scrollAreas.isEmpty),
            scrollAreas: available ? scrollAreas : []
        )
    }

    @ObservationIgnored private let dragMonitor = DragMonitor()

    @ObservationIgnored private let trusted: () -> Bool
    @ObservationIgnored var authorizeStart: () -> Bool = { true }
    @ObservationIgnored let refresh: ((Double) -> Void)?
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
        guard state != .running, state != .starting, authorizeStart() else { return }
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

        await prepareSession()
        let authorized = !terminating && state == .starting && authorizeStart()
        let access = hasAccess
        guard authorized, access else {
            state = access ? .paused : .setup
            return
        }

        scrollEnabled = input.start(
            shortcuts: settings.shortcuts,
            scrollModifier: settings.scrollModifier,
            onAction: { [weak self] action in self?.perform(action) ?? false },
            onScroll: { [weak self] point, sample in
                self?.scroll(at: point, sample: sample) ?? false
            }
        )

        if refresh == nil {
            dragMonitor.trackingChanged = { [weak self] in self?.syncRouting() }
            dragMonitor.start(
                canTrack: { [weak self] in self?.transition == Transition.none },
                windowUnderPointer: { [weak self] in self?.focusPanel.windowUnderPointer() ?? 0 },
                onBeginOrEnd: { [weak self] in self?.cancelWork() },
                onDrag: { [weak self] in self?.focusPanel.clear() },
                onUpdate: { [weak self] in self?.update() }
            )
            missionControl.start(
                onEnter: { [weak self] in self?.missionControlEntered() },
                onExit: { [weak self] in self?.missionControlExited() }
            )
            let pids = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
            Task { [observer] in await observer.observeAll(pids) }
        }

        state = .running
        syncRouting()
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

        updatePersistence(from: previous)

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
}

extension WindowManager {
    private func requestFocus(_ target: FocusTarget) {
        activation?.cancel()
        activation = nil
        focusRequests.select(target)
    }

    private func reconcileNavigation() {
        // Submit the panel's last transaction before WindowServer synchronizes
        // the window list. Never flush on intermediate animation frames.
        if !frameLoop.isRunning, focusPanel.current != nil { CATransaction.flush() }
        refreshIfIdle()
    }

    func settleNavigation() {
        guard navigation == nil else { return }
        guard let target = focusRequests.takeTarget() else {
            reconcileNavigation()
            return
        }

        performance.emitEvent("Focus activation", "window \(target.id)")
        activation = Task { [weak self, focus] in
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            await focus.activate(target, frontmost: pid)
            guard let self, !Task.isCancelled else { return }

            activation = nil

            if let ring = focusPanel.current, ring.id == target.id { focusPanel.apply(ring, settings: settings.focus) }
            reconcileNavigation()
        }
    }

    var fallbackDisplay: CGDirectDisplayID? {
        NSScreen.main?.displayID ?? areas.keys.min()
    }

    private func navigationDisplay(preferred: CGDirectDisplayID?) -> CGDirectDisplayID? {
        if let preferred {
            return areas[preferred] != nil && !fullscreenDisplays.contains(preferred) ? preferred : nil
        }

        if let main = fallbackDisplay, areas[main] != nil, !fullscreenDisplays.contains(main) { return main }
        return areas.keys.filter { !fullscreenDisplays.contains($0) }.min()
    }

    @discardableResult
    func perform(_ action: WindowAction, on display: CGDirectDisplayID? = nil) -> Bool {
        if action == .togglePause {
            return togglePause()
        }

        if state == .running, transition == .space {
            action.enqueue(in: &deferredActions)
            return true
        }
        guard state == .running, transition == .none, !dragMonitor.isHolding,
              let fallback = navigationDisplay(preferred: display)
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
        frameLoop.clearPendingDeltas()
        navigation = Task { [weak self] in
            await scan?.value
            await lookup?.value
            await self?.drainActions(fallback: fallback)
        }
        return true
    }

    func scroll(at point: CGPoint, sample: ScrollGesture.Sample) -> Bool {
        guard state == .running, transition == .none, !dragMonitor.isHolding,
              let display = areas.first(where: { $0.value.bounds.contains(point) })?.key,
              !fullscreenDisplays.contains(display)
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
        }
        focusLookup?.cancel()
        focusLookup = nil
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

        guard state == .running else { return }

        Task { [observer] in await observer.observe(frontmost) }

        if focusRequests.shouldYield(to: frontmost, navigating: navigation != nil)
            || frameLoop.isScrolling
        {
            cancelWork()
        }
        frameLoop.clearScrolledDisplay()

        // AX can restore focus after the switch scan has read the frontmost app.
        // Let update coalesce a follow-up behind that scan.
        guard transition == .none else { return update(reason: .focusChanged) }

        // The settling scan verifies our activation, including same-app window changes.
        // A duplicate AX lookup here would hold up the next shortcut.
        if let frontmost, focusRequests.expectsActivation(of: frontmost), activation != nil || frameLoop.isRunning {
            return refreshIfIdle(reason: .focusChanged)
        }

        if refresh == nil, !dragMonitor.isHolding, navigation == nil, worker == nil, let frontmost {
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

    func checkInventory() { refreshIfIdle(reason: .inventoryChanged) }

    func windowsChanged() { refreshIfIdle(reason: .windowsChanged) }

    func refreshIfIdle(reason: ScanReason = .windowsChanged) {
        guard state == .running, transition != .missionControl else { return }
        guard !frameLoop.isRunning, navigation == nil, activation == nil else {
            deferScan(reason)
            return
        }

        update(reason: reason)
    }

    private func deferScan(_ reason: ScanReason) {
        guard reason != .poll else { return }

        pending = pending.map { $0.merged(with: reason) } ?? reason
    }

    func missionControlEntered() {
        guard state == .running, transition != .missionControl else { return }

        deferredActions.removeAll()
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

    func beginTransition(_ next: Transition, immediate: Bool = true) {
        focusPanel.beginTransition()
        cancelDiscoveryTasks()
        cancelWork()
        dragMonitor.clear()
        transition = next

        if next == .space, immediate { update(reason: .spaceChanged) }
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

    func accessLost() {
        pause()
        state = .setup
    }

    func update(reason: ScanReason = .windowsChanged) {
        guard state == .running, transition != .missionControl else { return }
        guard hasAccess else {
            accessLost()
            return
        }
        guard navigation == nil, activation == nil else { return deferScan(reason) }

        dragMonitor.syncMouseState()

        // Coalesce bursts, preserving the highest-priority intent.
        // Discard a redundant poll while a scan or focus lookup is already running.
        guard worker == nil, focusLookup == nil else {
            deferScan(reason)
            return
        }

        let effectiveReason = pending.map { $0.merged(with: reason) } ?? reason
        pending = nil

        if let refresh { return refresh(Double(settings.padding)) }

        areas = NSScreen.displayAreas(padding: Double(settings.padding), gap: settings.gap)
        guard !areas.isEmpty else { return }

        let settled = frameLoop.settledScrollDisplay
        let activeDrag = dragMonitor.drag
        let task = Task { [weak self] in
            guard let self else { return }

            let snapshot = await scan(drag: activeDrag, settled: settled, reason: effectiveReason)
            guard !Task.isCancelled else { return }

            if let snapshot {
                apply(snapshot, settled: settled)
            }
            worker = nil
            drainPending()
        }

        worker = (task, effectiveReason.isInterruptible && activeDrag == nil)
        dragMonitor.finishReleasedDrag()
    }

    private func drainPending() {
        // Static writes also notify us at settlement, without forcing a fresh scan.
        guard let next = pending, next.isSwitching || (!frameLoop.isRunning && navigation == nil) else { return }

        pending = nil
        update(reason: next)
    }

    private func applySelection(_ selection: Desktop.Selection) {
        focusPanel.apply(selection.ring, settings: settings.focus)

        if selection.moving { frameLoop.start(on: selection.display) }

        if let target = selection.target { requestFocus(target) }
        indicator.refresh(selection.presentation)
        syncRouting()
    }

    func apply(_ snapshot: Desktop.Snapshot, settled: CGDirectDisplayID?) {
        focusRequests.didScan()
        scheduleSettlement(snapshot.settleAt)
        syncObservers(for: snapshot)
        focusPanel.apply(snapshot.ring, settings: settings.focus)

        if let display = snapshot.motion { frameLoop.start(on: display, reconcile: false) }
        fullscreenDisplays = snapshot.fullscreenDisplays
        indicator.refresh(snapshot.presentation, switching: transition == .space)
        transition = .none
        finishScroll(on: settled, target: snapshot.target)

        let queued = deferredActions
        deferredActions.removeAll()

        for action in queued { perform(action) }
    }

    private func finishScroll(on display: CGDirectDisplayID?, target: FocusTarget?) {
        guard frameLoop.consumeScrolledDisplay(display) else { return }

        if let target {
            requestFocus(target)
            settleNavigation()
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

    func pause(keepToggleShortcut: Bool) {
        guard state == .running else { return }

        missionControl.stop()
        missionControlWatchdog?.cancel()
        missionControlWatchdog = nil
        Task { [observer] in await observer.stopAll() }
        focusPanel.clear()
        polling?.cancel()
        polling = nil
        cancelDiscoveryTasks()
        transition = .none
        deferredActions.removeAll()
        cancelWork()

        if scrollEnabled {
            input.stop()
        }
        scrollEnabled = false
        dragMonitor.stop()
        indicator.clear()
        state = .paused

        if keepToggleShortcut {
            configurePausedShortcutTap()
        }
    }
}
