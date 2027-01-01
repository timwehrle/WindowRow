import AppKit

enum WindowRestoration {
    case pause, restore, quitKeepingLayout

    var endsManagement: Bool { self == .restore || self == .quitKeepingLayout }

    static func accessible(_ frame: CGRect, on screens: [CGDirectDisplayID: DisplayArea]) -> Bool {
        // A shared display edge can park a window at the bottom instead of the side.
        let titleBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(32, frame.height))
        return screens.values.contains {
            let overlap = titleBar.intersection($0.viewport)
            return overlap.width >= min(80, frame.width) && overlap.height >= min(16, frame.height)
        }
    }

    private static func nearestDisplay(
        to frame: CGRect, on screens: [CGDirectDisplayID: DisplayArea]
    ) -> DisplayArea? {
        /// Parked windows can overlap the physical display by just one point,
        /// outside its usable viewport. After disconnection even that overlap can disappear.
        func rank(_ screen: (key: CGDirectDisplayID, value: DisplayArea)) -> (CGFloat, CGFloat, CGDirectDisplayID) {
            let bounds = screen.value.bounds
            let overlap = bounds.intersection(frame)
            let dx = max(0, bounds.minX - frame.maxX, frame.minX - bounds.maxX)
            let dy = max(0, bounds.minY - frame.maxY, frame.minY - bounds.maxY)
            return (-overlap.width * overlap.height, dx * dx + dy * dy, screen.key)
        }
        return screens.min { rank($0) < rank($1) }?.value
    }

    func target(
        original: OriginalWindow, current: CGRect, screens: [CGDirectDisplayID: DisplayArea]
    ) -> CGRect? {
        guard !screens.isEmpty, !current.isEmpty else { return nil }

        if self != .restore, Self.accessible(current, on: screens) { return nil }

        let saved = original.frame
        let valid = !saved.isEmpty && saved.width <= 65536 && saved.height <= 65536
            && abs(saved.minX) < 1_000_000 && abs(saved.minY) < 1_000_000
        let preferred = self == .restore ? screens[original.display] : Self.nearestDisplay(to: current, on: screens)
        let fallback = screens[CGMainDisplayID()] ?? screens.keys.min().flatMap { screens[$0] }
        guard let area = preferred ?? fallback, !area.viewport.isEmpty else { return nil }

        let viewport = area.viewport
        var frame = self == .restore && valid ? saved : current

        if preferred != nil, self == .restore, valid {
            frame = saved.offsetBy(
                dx: area.bounds.minX - original.bounds.minX,
                dy: area.bounds.minY - original.bounds.minY
            )

            if Self.accessible(frame, on: screens), area.bounds.contains(frame) { return frame }
        }
        frame.size.width = min(frame.width, viewport.width)
        frame.size.height = min(frame.height, viewport.height)
        frame.origin.x = min(max(frame.minX, viewport.minX), viewport.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, viewport.minY), viewport.maxY - frame.height)
        return frame
    }

    /// Use fresh AX handles, including windows on inactive Spaces. Never raise
    /// windows, change Spaces or take an app out of native fullscreen.
    func apply(
        _ originals: [CGWindowID: OriginalWindow], screens: [CGDirectDisplayID: DisplayArea]
    ) async -> Set<CGWindowID> {
        guard !screens.isEmpty else { return [] }

        let batches = Dictionary(grouping: originals, by: { $0.value.owner })
        return await withTaskGroup(of: Set<CGWindowID>.self) { group in
            for (owner, records) in batches {
                group.addTask {
                    guard WindowOwner.current(owner.pid) == owner else { return Set(records.map(\.key)) }

                    let app = AXUIElementCreateApplication(owner.pid)
                    AXUIElementSetMessagingTimeout(app, 0.1)
                    var items = try? app.attribute(kAXWindowsAttribute) as? [AXUIElement]

                    if items?.isEmpty != false, app.enableManualAccessibility() {
                        items = try? app.attribute(kAXWindowsAttribute) as? [AXUIElement]
                    }
                    guard let windows = items else { return [] }

                    var completed = Set<CGWindowID>()
                    let deadline = ContinuousClock.now + .seconds(2)
                    for window in windows {
                        guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                        guard let id = try? window.windowID(timeout: 0.1),
                              let original = originals[id], original.owner == owner,
                              let attributes = try? WindowAttributes(window: window, cached: false),
                              attributes.standard, !attributes.modal, !attributes.fullscreen,
                              let position = window.currentPosition(), let size = window.currentSize() else { continue }

                        let current = CGRect(origin: position, size: size)

                        if let frame = target(original: original, current: current, screens: screens),
                           !move(window, from: current, to: frame) { continue }

                        completed.insert(id)
                    }
                    return completed
                }
            }
            var completed = Set<CGWindowID>()
            for await batch in group { completed.formUnion(batch) }
            return completed
        }
    }

    private func move(_ window: AXUIElement, from current: CGRect, to frame: CGRect) -> Bool {
        guard frame != current else { return true }
        guard window.setPosition(frame.origin) == .success else { return false }
        guard frame.size != current.size else { return true }

        return window.setSize(frame.size) == .success && window.setPosition(frame.origin) == .success
    }
}

extension WindowManager {
    func updatePersistence(from previous: Settings) {
        guard previous.rememberLayout != settings.rememberLayout, refresh == nil else { return }

        Task { [desktop, settings] in await desktop.setRememberLayout(settings.rememberLayout) }
    }

    func prepareSession() async {
        guard refresh == nil, !terminating else { return }

        recoveryTask = Task { [desktop, previous = recoveryTask, settings] in
            await previous?.value
            await desktop.beginSession(
                rememberLayout: settings.rememberLayout, screens: NSScreen.displayAreas(padding: 0, gap: 0)
            )
        }
        await recoveryTask?.value
    }

    func pause() {
        guard state == .running else { return }

        pause(keepToggleShortcut: true)
        recover(.pause)
    }

    func restorePositions() {
        pause(keepToggleShortcut: true)
        recover(.restore)
    }

    func shutdown() {
        terminating = true
        pause(keepToggleShortcut: false)
    }

    func finishShutdown() async {
        shutdown()
        recover(settings.restoreOnQuit ? .restore : .quitKeepingLayout)
        await recoveryTask?.value
    }

    private func recover(_ mode: WindowRestoration) {
        guard refresh == nil else { return }

        recoveryTask = Task { [desktop, previous = recoveryTask] in
            await previous?.value
            await desktop.stopSession(mode, screens: NSScreen.displayAreas(padding: 0, gap: 0))
        }
    }
}
