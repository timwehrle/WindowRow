import AppKit
import ApplicationServices
import Observation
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

    let workspaces = WorkspaceStore()
    private(set) var state = State.setup

    private var polling: Task<Void, Never>?
    private(set) var settings = Settings()
    private let desktop = Desktop()
    private let focusPanel = FocusPanel()
    private var worker: (task: Task<Void, Never>, interruptible: Bool)?
    private var pending = false

    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    private var navigation: Task<Void, Never>?
    private let focus = WindowFocus()
    private let observer = FocusObserver()
    private var activation: Task<Void, Never>?
    private var scrolled: CGDirectDisplayID?
    private var steps = 0
    @ObservationIgnored private var direct: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var lastScroll = 0.0
    private var areas: [CGDirectDisplayID: DisplayArea] = [:]
    @ObservationIgnored private var deltas: [CGDirectDisplayID: Int] = [:]

    private(set) var scrollEnabled = false
    private var monitor: Any?
    private var drag: Drag?
    private var lastUpdate = 0.0

    private let trusted: () -> Bool
    private let refresh: ((Double) -> Void)?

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
                onCycle: { [weak self] steps in
                    self?.cycle(steps) ?? false
                },
                onScroll: { [weak self] point, amount, precise in
                    self?.scroll(at: point, by: amount, precise: precise)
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

    func applySettings(_ updated: Settings) throws {
        guard updated != settings else { return }

        try updated.save()
        let intervalChanged = updated.interval != settings.interval
        settings = updated

        guard state == .running else { return }

        if intervalChanged {
            startPolling()
        }
        update()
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

                refreshIfIdle()
            }
        }
    }

    private func activate(_ target: FocusTarget) {
        activation?.cancel()
        activation = Task { [weak self, focus] in
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            await focus.activate(target, frontmost: pid)
            guard let self, !Task.isCancelled else { return }

            activation = nil
            refreshIfIdle()
        }
    }

    @discardableResult
    func cycle(_ direction: Int) -> Bool {
        guard state == .running, drag == nil, !areas.isEmpty,
              let fallback = NSScreen.main?.displayID ?? areas.keys.first
        else { return false }

        scrolled = nil
        steps += direction
        guard navigation == nil else { return true }

        worker?.task.cancel()
        worker = nil
        pending = false
        deltas.removeAll()
        direct.removeAll()
        navigation = Task { [weak self] in
            guard let self else { return }

            while steps != 0, !Task.isCancelled {
                let count = steps
                steps = 0
                let selection = await desktop.cycle(
                    steps: count,
                    fallback: fallback,
                    animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    settings: settings
                )
                guard !Task.isCancelled else { return }

                if let selection {
                    if selection.moving || displayLink != nil {
                        focusPanel.clear()
                        startFrames(on: selection.display)
                    } else {
                        focusPanel.apply(selection.ring, settings: settings.focus)
                    }
                    activate(selection.target)
                    workspaces.updateStack(order: selection.order)
                }
            }
            navigation = nil

            if displayLink == nil {
                update()
            }
        }
        return true
    }
}

// MARK: - Scrolling

extension WindowManager {
    private func scroll(at point: CGPoint, by amount: Int, precise: Bool) {
        guard state == .running, drag == nil,
              let display = areas.first(where: { $0.value.bounds.contains(point) })?.key
        else { return }

        // The last frame requests a fresh scan. Yield an in-progress poll
        // before it makes more synchronous AX queries ahead of the gesture.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
            pending = false
        }
        deltas[display, default: 0] += amount

        if precise {
            direct.insert(display)
        }
        scrolled = display
        lastScroll = CACurrentMediaTime()
        focusPanel.clear()
        startFrames(on: display)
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
        // At most one AX pass can be in flight. Late frames consume the latest input.
        guard frameTask == nil else { return }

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
            focusPanel.apply(frame.ring, settings: settings.focus)
            refreshIfIdle()
        }
        deltas.removeAll()
        direct.removeAll()
    }
}

// MARK: - Desktop updates

extension WindowManager {
    func refreshIfIdle() {
        // Switching apps via a shortcut emits activation notifications. The final
        // animation frame already requests a scan, so avoid blocking it with another.
        if displayLink == nil, navigation == nil {
            update(interruptible: true)
        }
    }

    func desktopChanged() {
        focusPanel.clear()
        cancelWork()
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

        let padding = Double(settings.padding)

        if let refresh {
            return refresh(padding)
        }

        if NSEvent.pressedMouseButtons & 1 == 0 {
            drag?.held = false
        }

        // Coalesce bursts into one fresh snapshot after the current pass.
        guard worker == nil else {
            pending = true
            return
        }

        areas = NSScreen.displayAreas(padding: padding, gap: settings.gap)
        guard !areas.isEmpty else { return }

        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        Task { [observer] in await observer.observe(pid) }
        let settled = displayLink == nil ? scrolled : nil
        let task = Task { [desktop, settings, drag, areas, weak self] in
            let snapshot = await desktop.tile(
                screens: areas,
                frontmost: pid,
                settings: settings,
                interaction: (drag, settled),
                animated: animated
            )
            guard let self, !Task.isCancelled else { return }

            if let snapshot {
                if let display = snapshot.motion {
                    focusPanel.clear()
                    startFrames(on: display)
                } else {
                    focusPanel.apply(snapshot.ring, settings: settings.focus)
                }
                workspaces.refresh(snapshot.apps, order: snapshot.order)
                finishScroll(on: settled, target: snapshot.target)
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

    private func finishScroll(on display: CGDirectDisplayID?, target: FocusTarget?) {
        guard let display, display == scrolled, displayLink == nil else { return }

        scrolled = nil

        if let target { activate(target) }
    }

    private func handleMouse(_ event: NSEvent) {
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
        scrolled = nil
        navigation?.cancel()
        navigation = nil
        steps = 0
        direct.removeAll()
        deltas.removeAll()
        worker?.task.cancel()
        worker = nil
        pending = false
    }

    func pause() {
        guard state == .running else { return }

        Task { [observer] in await observer.observe(nil) }
        focusPanel.clear()
        polling?.cancel()
        polling = nil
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
        workspaces.select(nil)
        state = .paused
    }
}

private extension NSScreen {
    static func displayAreas(padding: Double, gap: Int) -> [CGDirectDisplayID: DisplayArea] {
        // Convert AppKit's bottom-left coordinates to the window server's top-left origin.
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [:] }

        var areas: [CGDirectDisplayID: DisplayArea] = [:]
        for screen in screens {
            guard let id = screen.displayID else { continue }

            var area = screen.visibleFrame.insetBy(dx: padding, dy: padding)
            area.origin.y = top - area.maxY
            areas[id] = DisplayArea(bounds: CGDisplayBounds(id), viewport: area, gap: gap)
        }
        for id in areas.keys {
            let neighbors = areas.compactMap { $0.key == id ? nil : $0.value.bounds }
            areas[id]?.neighbors = neighbors
        }
        return areas
    }

    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
