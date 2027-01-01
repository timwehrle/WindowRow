import Foundation
import os
import Testing
@testable import WindowRow

@Test func `serialized settings round-trip through parse`() throws {
    let defaults = Settings()
    #expect(try Settings.parse(defaults.serialized()) == defaults)

    var custom = Settings()
    custom.rememberLayout = false
    custom.restoreOnQuit = false
    custom.interval = 250
    custom.padding = 8
    custom.gap = 16
    custom.columnWidth = .fixed(720)
    custom.fillSingleWindow = true
    custom.focusCentering = .onOverflow
    custom.freeScrolling = true
    custom.scrollModifier = .command
    custom.preferredWidths = [25, 50, 100]
    custom.focus.style = .native
    custom.focus.width = 1.5
    custom.focus.radius = 18
    custom.focus.opacity = 0.65
    custom.focus.duration = 0
    custom.shortcuts[.previousWindow] = Shortcut(configString: "cmd+alt+h")
    custom.shortcuts[.nextWindow] = Shortcut(configString: "cmd+alt+l")
    custom.shortcuts[.decreaseWidth] = nil
    custom.shortcuts[.moveWindowLeft] = Shortcut(configString: "ctrl+shift+left")
    custom.shortcuts[.toggleFloating] = nil
    custom.shortcuts[.toggleFullWidth] = Shortcut(configString: "alt+f")
    custom.shortcuts[.togglePause] = Shortcut(configString: "ctrl+alt+p")

    let toml = custom.serialized()
    #expect(try Settings.parse(toml) == custom)
    #expect(toml.contains("column_width = 720"))
    #expect(toml.contains("scroll_modifier = \"command\""))
    #expect(toml.contains("previous_window = \"alt+cmd+h\""))
    #expect(toml.contains("toggle_pause = \"ctrl+alt+p\""))
}

@Test func `legacy settings and shortcut formatting parse cleanly`() throws {
    let legacy = try Settings.parse("""
    [focus]
    style = "depth"
    intensity = 0.06
    [shortcuts]
    move_to_previous_space = "ctrl+alt+shift+left"
    move_to_next_space = ""
    """)
    #expect(legacy == Settings())
    #expect(!legacy.serialized().contains("move_to_"))

    let parsed = try #require(Shortcut(configString: "Control + Option + Shift + Left"))
    #expect(parsed.displayString == "⌃⌥⇧←")
    #expect(parsed.configString == "ctrl+alt+shift+left")

    #expect(Shortcut(configString: "shift+a") == nil)
    #expect(Shortcut(configString: "left") == nil)
    #expect(Shortcut(configString: "ctrl+") == nil)
    #expect(Shortcut(configString: "bogus+left") == nil)
}

@Test func `invalid settings are rejected`() {
    for invalid in [
        "remember_layout = 1",
        "restore_on_quit = yes",
        "poll_interval_ms = 0",
        "layout.gap = -1",
        "layout.fill_single_window = 1",
        "layout.center_focused_window = 'sometimes'",
        "[layout]\npadding = 129",
        "layout.column_width = 63",
        "layout.column_width = '0%'",
        "layout.column_width = '101%'",
        "layout.column_width = '50.5%'",
        "layout.column_width = '70'",
        "layout.gpa = 10",
        "[layout]\ngap = 1\ngap = 2",
        "[layout]\nfree_scrolling = 1",
        "[layout]\nscroll_modifier = 'shift'",
        "layout.preferred_widths = []",
        "layout.preferred_widths = [0]",
        "layout.preferred_widths = [101]",
        "layout.preferred_widths = [33, 33]",
        "layout.preferred_widths = [25,,50]",
        "layout.preferred_widths = [50.5]",
        "layout.preferred_widths = 50",
        "[shortcuts]\nnext_window = 'ctrl+alt+left'",
        "[focus]\nstyle='unknown'",
        "[focus]\nstyle=\"",
        "[focus]\ncolor='",
        "[focus]\ncolor=red",
        "[focus]\ncolor='#FF00'",
        "[focus]\ncolor='#X00000'",
        "[focus]\nradius='round'",
        "[focus]\nwidth=0",
        "[focus]\nwidth=7",
        "[focus]\nwidth=nan",
        "[focus]\nopacity=-1",
        "[focus]\nopacity=1.1",
        "[focus]\nradius=-1",
        "[focus]\nradius=65",
        "[focus]\nduration=-1",
        "[focus]\nduration=2001",
        "[focus]\nduration=1\nduration=2",
        "[focus]\n[focus]"
    ] {
        #expect(throws: (any Error).self) { try Settings.parse(invalid) }
    }
}

@Test func `saving settings creates missing directories and preserves symlinks`() throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "WindowRowSettingsTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    var settings = Settings()
    settings.gap = 20
    settings.focus.width = 3.5

    let direct = root.appending(path: "nested/windowrow/config.toml")
    try settings.save(to: direct)
    let loaded = try Settings.parse(String(contentsOf: direct, encoding: .utf8))
    #expect(loaded == settings)

    let target = root.appending(path: "dotfiles/config.toml")
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Settings().serialized().write(to: target, atomically: true, encoding: .utf8)

    let link = root.appending(path: "linked/config.toml")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    settings.padding = 24
    try settings.save(to: link)

    let attributes = try FileManager.default.attributesOfItem(atPath: link.path(percentEncoded: false))
    #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
    #expect(try Settings.parse(String(contentsOf: target, encoding: .utf8)) == settings)
}

@Test func `existing navigation bindings win over new defaults and conflicts are detected`() throws {
    let settings = try Settings.parse("shortcuts.next_window = 'alt+period'")
    #expect(settings.shortcuts[.increaseWidth] == nil)
    #expect(settings.shortcuts[.nextWindow] == Shortcut(configString: "alt+period"))
    #expect(throws: (any Error).self) {
        try Settings.parse("shortcuts.increase_width = 'alt+comma'")
    }

    let defaults = Settings.Shortcuts()
    let left = try #require(defaults[.previousWindow])
    #expect(defaults.conflictingAction(for: left, excluding: .nextWindow) == .previousWindow)
    #expect(defaults.conflictingAction(for: left, excluding: .previousWindow) == nil)
}

@Test func `application rules persist and older shortcuts keep Option F`() throws {
    let settings = try Settings.parse("""
    [shortcuts]
    toggle_full_width = "alt+f"
    [applications]
    "com.apple.FaceTime" = "float"
    'com.apple.Terminal' = 'tile'
    """)
    #expect(settings.shortcuts[.toggleFloating] == nil)
    #expect(settings.shortcuts[.toggleFullWidth] == Shortcut(configString: "alt+f"))
    #expect(settings.applications == ["com.apple.FaceTime": .float, "com.apple.Terminal": .tile])
    #expect(settings.changesLayout(from: Settings()))
    #expect(try Settings.parse(settings.serialized()) == settings)

    for entry in ["'' = 'float'", "'com.apple.FaceTime' = 'unknown'", "'a' = 'tile'\n\"a\" = 'float'"] {
        #expect(throws: (any Error).self) { try Settings.parse("[applications]\n" + entry) }
    }
}

@MainActor
@Test func `settings persistence serializes writes and coalesces updates during an in-flight save`() async throws {
    let enteredFirst = OSAllocatedUnfairLock(initialState: false)
    let releaseFirst = DispatchSemaphore(value: 0)
    defer { releaseFirst.signal() }
    let written = OSAllocatedUnfairLock(initialState: [Int]())

    let persistence = SettingsPersistence(delay: .milliseconds(10)) { settings in
        if settings.gap == 10 {
            enteredFirst.withLock { $0 = true }
            _ = releaseFirst.wait(timeout: .now() + 2)
        }
        written.withLock { $0.append(settings.gap) }
    }

    var first = Settings()
    first.gap = 10
    persistence.schedule(first) { _ in }

    let deadline = ContinuousClock.now + .seconds(1)
    while !enteredFirst.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(enteredFirst.withLock { $0 })

    // Queue intermediate and final updates while the first write is still in flight.
    var second = Settings()
    second.gap = 20
    persistence.schedule(second) { _ in }

    var third = Settings()
    third.gap = 30
    persistence.schedule(third) { _ in }
    persistence.flush()

    releaseFirst.signal()
    await persistence.waitForIdle()

    #expect(written.withLock { $0 } == [10, 30])
}

@Test func `percentage defaults survive editing presets and advanced settings`() throws {
    var settings = try Settings.parse("""
    poll_interval_ms = 250
    [layout]
    column_width = "42%"
    [focus]
    duration = 0
    radius = 14
    """)
    #expect(settings.columnWidth == .preset(42))
    #expect(settings.changesLayout(from: Settings()))
    settings.preferredWidths = [25, 50]
    settings.applications["org.example.Editor"] = .tile
    let restored = try Settings.parse(settings.serialized())
    #expect(restored == settings)
    #expect(restored.focus.duration == 0)
    #expect(restored.focus.radius == 14)
    #expect(restored.interval == 250)
}
