import Foundation
import Testing

@Test func `serialized settings round-trip through parse`() throws {
    let defaults = Settings()
    #expect(try Settings.parse(defaults.serialized()) == defaults)

    var custom = Settings()
    custom.interval = 250
    custom.padding = 8
    custom.gap = 16
    custom.columnWidth = 720
    custom.focus.style = .native
    custom.focus.width = 1.5
    custom.focus.radius = 18
    custom.focus.opacity = 0.65
    custom.focus.duration = 0
    custom.shortcuts.previousWindow = Shortcut(configString: "cmd+alt+h")
    custom.shortcuts.nextWindow = Shortcut(configString: "cmd+alt+l")

    let toml = custom.serialized()
    #expect(try Settings.parse(toml) == custom)
    #expect(toml.contains("column_width = 720"))
    #expect(toml.contains("width = 1.5"))
    #expect(toml.contains("opacity = 0.65"))
    #expect(toml.contains("style = \"native\""))
    #expect(toml.contains("previous_window = \"alt+cmd+h\""))
}

@Test func `shortcut config parsing and display formatting`() throws {
    let legacy = try Settings
        .parse("[shortcuts]\nmove_to_previous_space = 'ctrl+alt+shift+left'\nmove_to_next_space = ''")
    #expect(legacy == Settings())
    #expect(!legacy.serialized().contains("move_to_"))

    let parsed = try #require(Shortcut(configString: "Control + Option + Shift + Left"))
    #expect(parsed.displayString == "⌃⌥⇧←")
    #expect(parsed.configString == "ctrl+alt+shift+left")

    #expect(Shortcut(configString: "shift+a") == nil)
    #expect(throws: (any Error).self) {
        try Settings.parse("[shortcuts]\nnext_window = 'ctrl+alt+left'")
    }
    #expect(Shortcut(configString: "left") == nil)
    #expect(Shortcut(configString: "ctrl+") == nil)
    #expect(Shortcut(configString: "bogus+left") == nil)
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

    let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
    #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
    #expect(try Settings.parse(String(contentsOf: target, encoding: .utf8)) == settings)
}

@Test func `free scrolling is opt in and survives saving`() throws {
    #expect(try !Settings.parse("[layout]\ngap = 8").freeScrolling)
    let settings = try Settings.parse("[layout]\nfree_scrolling = true")
    #expect(settings.freeScrolling)
    #expect(try Settings.parse(settings.serialized()).freeScrolling)
    #expect(throws: (any Error).self) {
        try Settings.parse("[layout]\nfree_scrolling = 1")
    }
}

@Test func `width presets and shortcuts round trip and reject invalid lists`() throws {
    let settings = try Settings.parse("""
    [layout]
    preferred_widths = [100, 25, 50]
    [shortcuts]
    increase_width = "cmd+shift+period"
    decrease_width = ""
    """)
    #expect(settings.preferredWidths == [25, 50, 100])
    #expect(settings.shortcuts.decreaseWidth == nil)
    #expect(settings.shortcuts.increaseWidth == Shortcut(configString: "cmd+shift+period"))
    #expect(try Settings.parse(settings.serialized()) == settings)
    for value in ["[]", "[0]", "[101]", "[33, 33]", "[25,,50]", "[50.5]", "50"] {
        #expect(throws: (any Error).self) { try Settings.parse("layout.preferred_widths = " + value) }
    }
}

@Test func `existing navigation bindings win over new defaults but explicit conflicts fail`() throws {
    let settings = try Settings.parse("shortcuts.next_window = 'alt+period'")
    #expect(settings.shortcuts.increaseWidth == nil)
    #expect(settings.shortcuts.nextWindow == Shortcut(configString: "alt+period"))
    #expect(throws: (any Error).self) {
        try Settings.parse("shortcuts.increase_width = 'alt+comma'")
    }
}
