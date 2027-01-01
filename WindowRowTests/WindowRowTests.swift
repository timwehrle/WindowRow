import AppKit
import os
import Testing
@testable import WindowRow

@MainActor
@Test func `denied access never requests layout`() async {
    let manager = WindowManager(
        trusted: { false },
        refresh: { _ in
            Issue.record("Layout requested without permission")
        }
    )
    await manager.start()
    manager.update()
    #expect(manager.state == .setup)
}

@MainActor
@Test(arguments: [true, false])
func `startup interrupted by license loss only requests setup without Accessibility`(access: Bool) async {
    var trusted = true
    let manager = WindowManager(
        trusted: { trusted },
        refresh: { _ in Issue.record("Interrupted startup requested layout") }
    )
    manager.authorizeStart = { [weak manager] in
        guard manager?.state == .starting else { return true }

        trusted = access
        return false
    }

    await manager.start()
    #expect(manager.state == (access ? .paused : .setup))
}

@MainActor
@Test func `pause resume and permission loss`() async throws {
    var allowed = true
    var requests: [Double] = []
    let manager = WindowManager(trusted: { allowed }, refresh: { requests.append($0) })
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == [23])
    manager.pause()
    manager.update()
    #expect(manager.state == .paused)
    #expect(requests == [23])
    await manager.start()
    #expect(manager.state == .running)
    #expect(requests == [23, 23])
    allowed = false
    manager.update()
    #expect(manager.state == .setup)
    #expect(requests == [23, 23])
}

@Test func `rapid focus selects only the final target and tolerates delayed activation`() {
    var focus = FocusCoordinator()
    focus.select(FocusTarget(id: 1, pid: 10))
    #expect(focus.takeTarget()?.id == 1)
    for id in 2 ... 100 {
        focus.select(FocusTarget(id: UInt32(id), pid: 20))
    }
    #expect(!focus.shouldYield(to: 10, navigating: true))
    #expect(!focus.shouldYield(to: 20, navigating: false))
    #expect(focus.shouldYield(to: 30, navigating: false))
    #expect(focus.takeTarget()?.id == 100)
    #expect(focus.expectsActivation(of: 20))
    #expect(!focus.expectsActivation(of: 10))
    #expect(focus.takeTarget() == nil)
    focus.didScan()
    #expect(!focus.expectsActivation(of: 20))
    #expect(focus.shouldYield(to: 20, navigating: true))
}

@MainActor
@Test func `Mission Control pauses updates including screen changes and ignores duplicates`() async throws {
    var requests = 0
    let manager = WindowManager(
        trusted: { true },
        refresh: { _ in requests += 1 },
        missionControlActive: { _ in true },
        missionControlCheckInterval: .seconds(60)
    )
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == 1)

    // Duplicate exit outside Mission Control is ignored.
    manager.missionControlExited()
    #expect(requests == 1)

    manager.missionControlEntered()
    manager.missionControlEntered()
    manager.update()
    manager.focusChanged()
    manager.spaceChanged()
    manager.desktopChanged()
    #expect(requests == 1)

    manager.missionControlExited()
    #expect(requests == 2)
    manager.missionControlExited()
    #expect(requests == 2)
}

@MainActor
@Test func `Mission Control recovers when exit notification never arrives`() async throws {
    var requests = 0
    let overlayVisible = OSAllocatedUnfairLock<Bool?>(initialState: true)
    let manager = WindowManager(
        trusted: { true },
        refresh: { _ in requests += 1 },
        missionControlActive: { _ in overlayVisible.withLock { $0 } },
        missionControlCheckInterval: .milliseconds(20)
    )
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == 1)

    manager.missionControlEntered()
    try await Task.sleep(for: .milliseconds(50))
    #expect(requests == 1)

    // Unavailable WindowServer snapshot must not prematurely exit Mission Control.
    overlayVisible.withLock { $0 = nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(requests == 1)

    overlayVisible.withLock { $0 = false }
    let deadline = ContinuousClock.now + .seconds(1)
    while requests == 1, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(requests == 2)
}

@MainActor
@Test func `focus restoration during a Space switch requests another scan`() async throws {
    var requests = 0
    let manager = WindowManager(
        trusted: { true },
        refresh: { _ in requests += 1 },
        frontmostPID: { 42 }
    )
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)

    manager.spaceChanged()
    let beforeFocus = requests
    manager.focusChanged(pid: 42)
    #expect(requests == beforeFocus + 1)
}

@MainActor
@Test func `background focus notifications do not trigger updates`() async throws {
    var requests = 0
    let manager = WindowManager(
        trusted: { true },
        refresh: { _ in requests += 1 },
        frontmostPID: { 42 }
    )
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == 1)

    manager.focusChanged(pid: 99)
    #expect(requests == 1)

    manager.focusChanged(pid: 42)
    #expect(requests == 2)
}

@MainActor
@Test func `re-enabling focus border requests a focus refresh when no ring is cached`() async throws {
    var requests = 0
    let manager = WindowManager(trusted: { true }, refresh: { _ in requests += 1 })
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == 1)

    var disabled = manager.settings
    disabled.focus.style = .native
    try manager.applySettings(disabled, persist: false)
    #expect(requests == 1)

    var enabled = disabled
    enabled.focus.style = .border
    try manager.applySettings(enabled, persist: false)
    #expect(requests == 2)
}

@Test func `scan reasons preserve higher priority intent when coalescing`() {
    #expect(ScanReason.poll.merged(with: .focusChanged) == .focusChanged)
    #expect(ScanReason.focusChanged.merged(with: .poll) == .focusChanged)
    #expect(ScanReason.windowsChanged.merged(with: .spaceChanged) == .spaceChanged)
    #expect(ScanReason.spaceChanged.merged(with: .windowsChanged) == .spaceChanged)
    #expect(ScanReason.poll.isInterruptible)
    #expect(ScanReason.focusChanged.isInterruptible)
    #expect(!ScanReason.spaceChanged.isInterruptible)
    #expect(!ScanReason.toggleFloating.isInterruptible)
}

@MainActor
private final class SpyWindowInput: WindowInputManaging {
    struct StartCall {
        let shortcuts: Settings.Shortcuts
        let scrollModifier: ScrollModifier
        let interceptScroll: Bool
    }

    var startCalls: [StartCall] = []
    var updateCalls: [(shortcuts: Settings.Shortcuts, scrollModifier: ScrollModifier)] = []
    var stopCount = 0
    var shortcutsEnabled = false
    var scrollAreas: [CGRect] = []

    func setRouting(shortcuts: Bool, scrollAreas: [CGRect]) {
        shortcutsEnabled = shortcuts
        self.scrollAreas = scrollAreas
    }

    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier,
        interceptScroll: Bool,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    ) -> Bool {
        startCalls.append(StartCall(
            shortcuts: shortcuts,
            scrollModifier: scrollModifier,
            interceptScroll: interceptScroll
        ))
        return true
    }

    func update(shortcuts: Settings.Shortcuts, scrollModifier: ScrollModifier) {
        updateCalls.append((shortcuts, scrollModifier))
    }

    func stop() {
        stopCount += 1
    }

    func recordShortcut(_ handle: @escaping (NSEvent) -> Void) {}
    func stopRecording() {}
}

@MainActor
@Test func `injected window input tracks start update pause and shutdown`() async throws {
    let input = SpyWindowInput()
    let manager = WindowManager(trusted: { true }, refresh: { _ in }, input: input)
    defer { manager.shutdown() }

    await manager.start()
    try #require(manager.state == .running)
    #expect(manager.scrollEnabled)
    #expect(input.startCalls.count == 1)
    #expect(input.startCalls[0].interceptScroll)

    var updated = manager.settings
    updated.shortcuts[.togglePause] = Shortcut(configString: "ctrl+alt+p")
    updated.scrollModifier = .command
    try manager.applySettings(updated, persist: false)
    #expect(input.updateCalls.count == 1)
    #expect(input.updateCalls[0].scrollModifier == .command)

    manager.pause()
    #expect(manager.state == .paused)
    #expect(!manager.scrollEnabled)
    #expect(input.stopCount == 1)
    #expect(input.startCalls.count == 2)
    #expect(!input.startCalls[1].interceptScroll)
    #expect(input.startCalls[1].shortcuts[.togglePause] == Shortcut(configString: "ctrl+alt+p"))

    // Clearing togglePause while paused stops the paused shortcut tap.
    var cleared = manager.settings
    cleared.shortcuts[.togglePause] = nil
    try manager.applySettings(cleared, persist: false)
    #expect(input.stopCount == 2)
}

@MainActor
@Test func `shortcuts are consumed while switching Spaces but pass through Mission Control`() async throws {
    let manager = WindowManager(trusted: { true }, refresh: { _ in })
    defer { manager.shutdown() }
    await manager.start()
    try #require(manager.state == .running)
    manager.spaceChanged()
    #expect(manager.perform(.focus(1)))
    #expect(manager.perform(.increaseWidth))
    manager.missionControlEntered()
    #expect(!manager.perform(.focus(1)))
}

@MainActor
@Test func `full screen on the presented display leaves shortcuts available on the other desktop`() async throws {
    let input = SpyWindowInput()
    let manager = WindowManager(trusted: { true }, refresh: { _ in }, input: input)
    defer { manager.shutdown() }
    await manager.start()
    try #require(manager.state == .running)
    let first = CGRect(x: 0, y: 0, width: 900, height: 600)
    let second = first.offsetBy(dx: 900, dy: 0)
    manager.areas = [1: DisplayArea(bounds: first, viewport: first), 2: DisplayArea(bounds: second, viewport: second)]
    let spaces = DisplaySpaces(
        active: [1: SpaceInfo(id: SpaceID(rawValue: 10), index: 1, count: 1, isFullscreen: true)],
        live: [SpaceID(rawValue: 10)]
    )
    let presentation = StripPresentation(display: 1, spaces: spaces, strip: nil, owners: [:])
    manager.apply(
        .init(presentation: presentation, fullscreenDisplays: [1], motion: nil, target: nil, ring: nil),
        settled: nil
    )
    #expect(input.shortcutsEnabled)
    #expect(input.scrollAreas == [second])
    #expect(!manager.perform(.focus(1), on: 1))
    #expect(manager.perform(.focus(1)))
    manager.apply(
        .init(presentation: presentation, fullscreenDisplays: [1, 2], motion: nil, target: nil, ring: nil),
        settled: nil
    )
    #expect(!input.shortcutsEnabled)
    #expect(input.scrollAreas.isEmpty)
    #expect(!manager.perform(.focus(1)))
}

@MainActor
@Test(arguments: [false, true])
func `static writes drain coalesced notifications without starting a scan cycle`(structural: Bool) async throws {
    guard let display = NSScreen.main?.displayID else { return }

    var scans = 0
    let manager = WindowManager(trusted: { true }, refresh: { _ in scans += 1 })
    defer { manager.shutdown() }
    await manager.start()
    try #require(manager.state == .running)
    let presentation = StripPresentation(display: display, spaces: .empty, strip: nil, owners: [:])
    let snapshot = Desktop.Snapshot(
        presentation: presentation,
        fullscreenDisplays: [],
        motion: display,
        target: nil,
        ring: nil
    )
    var settings = manager.settings
    settings.interval = 5000
    try manager.applySettings(settings, persist: false)
    let initial = scans
    manager.apply(snapshot, settled: nil)
    manager.checkInventory()

    if structural { manager.windowsChanged() }
    #expect(scans == initial)
    let deadline = ContinuousClock.now + .milliseconds(350)
    while scans == initial, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(scans == initial + 1)
    manager.apply(snapshot, settled: nil)
    try await Task.sleep(for: .milliseconds(60))
    #expect(scans == initial + 1)
}

@Test func `inventory checks survive busy periods and still permit idle skipping`() {
    #expect(ScanReason.inventoryChanged.canSkipUnchanged)
    #expect(ScanReason.poll.merged(with: .inventoryChanged) == .inventoryChanged)
    #expect(ScanReason.inventoryChanged.merged(with: .poll) == .inventoryChanged)
    #expect(ScanReason.inventoryChanged.merged(with: .focusChanged) == .focusChanged)
    #expect(!ScanReason.windowsChanged.canSkipUnchanged)
}
