import AppKit
import Testing
@testable import WindowRow

private let screen = DisplayArea(
    bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
    viewport: CGRect(x: 0, y: 30, width: 1200, height: 810)
)
private let owner = WindowOwner(pid: 70, bundle: "example.editor", launched: Date(timeIntervalSince1970: 123))
private let original = OriginalWindow(
    owner: owner, display: 1, bounds: screen.bounds, frame: CGRect(x: 90, y: 80, width: 580, height: 490)
)

@Test func `pause rescues side and bottom parking without touching accessible windows`() throws {
    for mode in [WindowRestoration.pause, .quitKeepingLayout] {
        #expect(mode.target(original: original, current: original.frame, screens: [1: screen]) == nil)
        for origin in [CGPoint(x: -579, y: 30), CGPoint(x: 1199, y: 30), CGPoint(x: 0, y: 899)] {
            let parked = CGRect(origin: origin, size: original.frame.size)
            let target = try #require(mode.target(original: original, current: parked, screens: [1: screen]))
            #expect(screen.viewport.contains(target))
            #expect(target.size == parked.size)
        }
    }
}

@Test func `rescuing a parked window follows its current display while restoring uses its original display`() throws {
    let second = DisplayArea(
        bounds: screen.bounds.offsetBy(dx: 1200, dy: 0),
        viewport: screen.viewport.offsetBy(dx: 1200, dy: 0)
    )
    let screens: [CGDirectDisplayID: DisplayArea] = [1: screen, 2: second]
    for origin in [CGPoint(x: 2399, y: 30), CGPoint(x: 1200, y: 899), CGPoint(x: 2700, y: 30)] {
        let parked = CGRect(origin: origin, size: original.frame.size)
        for mode in [WindowRestoration.pause, .quitKeepingLayout] {
            let target = try #require(mode.target(original: original, current: parked, screens: screens))
            #expect(second.viewport.contains(target))
            #expect(target.size == parked.size)
        }
        #expect(WindowRestoration.restore.target(original: original, current: parked, screens: screens) == original
            .frame)
    }
}

@Test func `restore translates a moved display and fits an undersized replacement`() {
    let current = CGRect(x: 1200, y: 50, width: 900, height: 740)
    let moved = DisplayArea(
        bounds: screen.bounds.offsetBy(dx: 1200, dy: 60),
        viewport: screen.viewport.offsetBy(dx: 1200, dy: 60)
    )
    let mode = WindowRestoration.restore
    #expect(mode.target(original: original, current: current, screens: [1: screen]) == original.frame)
    #expect(mode.target(original: original, current: current, screens: [1: moved])
        == original.frame.offsetBy(dx: 1200, dy: 60))
    let small = CGRect(x: -400, y: 0, width: 400, height: 300)
    let replacement = DisplayArea(bounds: small, viewport: small)
    #expect(mode.target(original: original, current: current, screens: [2: replacement]) == small)
    #expect(mode.target(original: original, current: current, screens: [:]) == nil)
}

private func inventory() -> WindowInventory {
    var visible = WindowInventory([])
    visible.existing = [1, 2, 3]
    for id in visible.existing {
        visible.owners[id] = owner.pid
        visible.bounds[id] = original.frame
    }
    return visible
}

private func temporaryFiles() -> SessionFiles {
    SessionFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
}

@Test func `interruption preserves the first frame and releases floated and restored windows`() {
    let files = temporaryFiles()
    defer { try? FileManager.default.removeItem(at: files.directory) }
    var session = WindowSession(files: files)
    var visible = inventory()
    session
        .capture(visible: visible, candidates: [1, 2, 3], groups: [1: [1, 2, 3]], screens: [1: screen]) { _ in owner }
    visible.bounds[1] = screen.viewport
    session.capture(visible: visible, candidates: [1, 2, 3], groups: [1: [1, 2]], screens: [1: screen]) { _ in owner }

    var restarted = WindowSession(files: files)
    var rows: [SpaceKey: Strip] = [:]
    var floating = FloatingWindows()
    restarted.load(live: visible.owners, strips: &rows, floating: &floating) { _ in owner }
    #expect(restarted.originals == [1: original, 2: original])
    restarted.complete([1])
    #expect(files.read(.recovery, as: [CGWindowID: OriginalWindow].self) == [2: original])
    restarted.complete([2])
    #expect(!FileManager.default.fileExists(atPath: files.directory.appending(path: "recovery.json").path))
}

@Test func `relaunch uses saved slots and floating override even when geometry gives a different order`() throws {
    let files = temporaryFiles()
    defer { try? FileManager.default.removeItem(at: files.directory) }
    var session = WindowSession(files: files)
    session.setRememberLayout(true)
    let key = SpaceKey(display: 1, space: SpaceID(rawValue: 123))
    let visible = inventory()
    var floating = FloatingWindows()
    let groups = floating.tiledGroups([1: [3, 2, 1]], visible: visible, rules: [:], toggle: 2, placements: [:])
    session.capture(visible: visible, candidates: [1, 2, 3], groups: groups, screens: [1: screen]) { _ in owner }
    var strip = Strip()
    strip.arrange([3, 2, 1], focused: 1, viewport: 1200, settings: Settings())
    strip.cycleWidth(of: 3, increasing: true, settings: Settings())
    strip.toggleFullWidth(of: 3)
    session.save(strips: [key: strip], floating: floating)
    session.complete([1, 3])

    var restarted = WindowSession(files: files)
    restarted.setRememberLayout(true)
    var rows: [SpaceKey: Strip] = [:]
    var restored = FloatingWindows()
    restarted.load(live: visible.owners, strips: &rows, floating: &restored) { _ in owner }
    let tiled = restored.tiledGroups([1: [1, 2, 3]], visible: visible, rules: [:], toggle: nil, placements: [:])
    #expect(tiled[1] == [1, 3])
    var row = try #require(rows[key])
    row.arrange(
        tiled[1] ?? [],
        focused: nil,
        viewport: 1500,
        settings: Settings(),
        retainMissing: visible.existing.contains
    )
    #expect(row.order == [3, 1])
    #expect(row.focus == 1)
    #expect(row.width(of: 3) == 1500)
    row.toggleFullWidth(of: 3)
    #expect(row.width(of: 3) == Settings.ColumnWidth.preset(66).points(viewport: 1500, gap: 12))
    row.arrange([1, 2, 3], focused: 2, viewport: 1500, settings: Settings())
    #expect(row.order == [3, 2, 1])
    restarted.setRememberLayout(false)
    #expect(files.read(.layout, as: SavedLayout.self) == nil)
}

@Test func `restored manual width survives a smaller display and invalid saved slots are rejected`() throws {
    var strip = Strip()
    strip.arrange(
        [1],
        focused: 1,
        viewport: 1500,
        settings: Settings(),
        resize: Strip.Resize(id: 1, edge: .right, width: 713)
    )
    var row = try #require(Strip(snapshot: strip.snapshot, matching: [1]))
    row.arrange([1], focused: 1, viewport: 500, settings: Settings())
    #expect(row.width(of: 1) == 500)
    row.arrange([1], focused: 1, viewport: 1200, settings: Settings())
    #expect(row.width(of: 1) == 713)
    let slot = Strip.Snapshot.Slot(id: 1, width: .preset(Int.max), previous: nil)
    let bad = Strip.Snapshot(slots: [slot, slot], focus: nil, scroll: 0)
    #expect(Strip(snapshot: bad, matching: [1]) == nil)
    let invalid = Strip.Snapshot(slots: [slot], focus: nil, scroll: Int.max)
    var safe = try #require(Strip(snapshot: invalid, matching: [1]))
    safe.arrange([1], focused: 1, viewport: 1012, settings: Settings())
    #expect(safe.width(of: 1) == 500)
}

@Test func `reused PID and window ID cannot reclaim another process's layout or recovery frame`() {
    let files = temporaryFiles()
    defer { try? FileManager.default.removeItem(at: files.directory) }
    var session = WindowSession(files: files)
    session.setRememberLayout(true)
    session.capture(visible: inventory(), candidates: [1], groups: [1: [1]], screens: [1: screen]) { _ in owner }
    var strip = Strip()
    strip.arrange([1], focused: 1, viewport: 1000, settings: Settings())
    session.save(strips: [SpaceKey(display: 1, space: SpaceID(rawValue: 1)): strip], floating: FloatingWindows())

    var restarted = WindowSession(files: files)
    restarted.setRememberLayout(true)
    var rows: [SpaceKey: Strip] = [:]
    var floating = FloatingWindows()
    restarted.load(live: [1: owner.pid], strips: &rows, floating: &floating) { pid in
        WindowOwner(pid: pid, bundle: owner.bundle, launched: Date(timeIntervalSince1970: 456))
    }
    #expect(rows.isEmpty)
    #expect(restarted.originals.isEmpty)
}

@Test func `corrupt layout does not prevent interrupted session recovery`() throws {
    let files = temporaryFiles()
    defer { try? FileManager.default.removeItem(at: files.directory) }
    #expect(files.write([CGWindowID(1): original], to: .recovery))
    try Data("{".utf8).write(to: files.directory.appending(path: "layout.json"))
    var restarted = WindowSession(files: files)
    restarted.setRememberLayout(true)
    var rows: [SpaceKey: Strip] = [:]
    var floating = FloatingWindows()
    restarted.load(live: [1: owner.pid], strips: &rows, floating: &floating) { _ in owner }
    #expect(rows.isEmpty)
    #expect(restarted.originals == [1: original])
}
