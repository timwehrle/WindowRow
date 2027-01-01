import AppKit
import Foundation
import Testing
@testable import WindowRow

@Test func `moving focus right slides the front icon left and brings its neighbor to center`() {
    let apps = ["a", "b", "c"]
    let first = IconRow(apps: apps, focused: 0)
    let second = IconRow(apps: apps, focused: 1)
    let middle = first.sliding(to: second, progress: 0.5)
    #expect(middle.positions == ["a": -0.5, "b": 0.5, "c": 1.5])
    #expect(second.positions == ["a": -1, "b": 0, "c": 1])
    #expect(middle.sliding(to: first, progress: 0) == middle)
    #expect(middle.sliding(to: first, progress: 0.5).positions["a"] == -0.25)
    #expect(middle.sliding(to: first, progress: 1) == first)
}

@Test func `several windows from the same app share one icon`() {
    let row = IconRow(apps: ["a", "b", "b", "a", "c"], focused: 2)
    #expect(row.positions == ["a": -1, "b": 0, "c": 1])
}

@Test func `wrapping between rightmost and leftmost moves all icons in one direction`() {
    let apps = ["xcode", "safari", "terminal", "spotify"]
    let rightmost = IconRow(apps: apps, focused: 3)
    let leftmost = IconRow(apps: apps, focused: 0)

    let rewind = rightmost.sliding(to: leftmost, progress: 0.5)
    #expect(rewind.positions == ["xcode": -1.5, "safari": -0.5, "terminal": 0.5, "spotify": 1.5])

    let forward = leftmost.sliding(to: rightmost, progress: 0.5)
    #expect(forward.positions == ["xcode": -1.5, "safari": -0.5, "terminal": 0.5, "spotify": 1.5])

    let three = ["xcode", "safari", "spotify"]
    let wrapThree = IconRow(apps: three, focused: 2).sliding(to: IconRow(apps: three, focused: 0), progress: 0.5)
    #expect(wrapThree.positions == ["xcode": -1, "safari": 0, "spotify": 1])
}

private let desktopSpaces = DisplaySpaces(
    active: [
        1: SpaceInfo(id: SpaceID(rawValue: 10), index: 1, count: 2),
        2: SpaceInfo(id: SpaceID(rawValue: 20), index: 2, count: 2)
    ],
    live: [SpaceID(rawValue: 10), SpaceID(rawValue: 20)]
)

@Test func `incomplete Space scans preserve column order widths focus and scroll`() {
    let key = desktopSpaces.key(for: 1)
    var strip = Strip()
    strip.arrange(
        [1, 2, 3], focused: 2, viewport: 800, settings: Settings(),
        resize: Strip.Resize(id: 2, edge: .right, width: 450)
    )
    strip.pan(by: 100)
    let scroll = strip.scroll
    let width = strip.width(of: 2)
    var previous: SpaceScan?
    for ids: [CGWindowID] in [[1, 3], [3, 1], [], [3, 2, 1], [1, 2, 3]] {
        let sample = SpaceScan(displays: [1], spaces: desktopSpaces, groups: [1: ids], previous: previous)
        previous = sample
        let wait = sample.needsConfirmation(
            committed: desktopSpaces, strips: [key: strip], switching: true, stillAssigned: { _, _ in true }
        )

        if !wait {
            strip.arrange(ids, focused: nil, viewport: 800, settings: Settings())
        }
        #expect(wait == (ids != [1, 2, 3]))
    }
    #expect(strip.order == [1, 2, 3])
    #expect(strip.focus == 2)
    #expect(strip.width(of: 2) == width)
    #expect(strip.scroll == scroll)
}

@Test func `switch confirmation waits briefly for incoming focus and resets on app changes`() {
    var previous: SpaceScan?
    func waiting(_ pid: pid_t, focus: CGWindowID?) -> Bool {
        let sample = SpaceScan(
            displays: [1], spaces: desktopSpaces, groups: [1: [42]],
            frontmost: pid, focus: focus, previous: previous
        )
        previous = sample
        return sample.needsConfirmation(
            committed: desktopSpaces, strips: [:], switching: true, stillAssigned: { _, _ in false }
        )
    }
    #expect(waiting(1, focus: 99))
    #expect(waiting(1, focus: 99))
    #expect(waiting(1, focus: nil))
    #expect(waiting(1, focus: nil))
    #expect(waiting(1, focus: nil))
    #expect(waiting(2, focus: nil))
    #expect(waiting(2, focus: nil))
    #expect(waiting(2, focus: nil))
    #expect(!waiting(2, focus: nil))
    #expect(waiting(2, focus: 42))
    #expect(!waiting(2, focus: 42))
}

@Test func `switching again restarts confirmation even when both Spaces are empty`() {
    let first = SpaceScan(displays: [1], spaces: desktopSpaces, groups: [:])
    let other = DisplaySpaces(
        active: [1: SpaceInfo(id: SpaceID(rawValue: 20), index: 2, count: 2)],
        live: [SpaceID(rawValue: 10), SpaceID(rawValue: 20)]
    )
    let second = SpaceScan(displays: [1], spaces: other, groups: [:], previous: first)
    let confirmed = SpaceScan(displays: [1], spaces: other, groups: [:], previous: second)
    func waiting(_ sample: SpaceScan) -> Bool {
        sample.needsConfirmation(
            committed: desktopSpaces,
            strips: [:],
            switching: true,
            stillAssigned: { _, _ in false }
        )
    }
    #expect(waiting(first))
    #expect(waiting(second))
    #expect(!waiting(confirmed))
}

@Test func `creating a desktop without entering it requires fresh matching scans`() {
    let created = DisplaySpaces(
        active: [
            1: SpaceInfo(id: SpaceID(rawValue: 10), index: 1, count: 3),
            2: SpaceInfo(id: SpaceID(rawValue: 20), index: 2, count: 3)
        ],
        live: [SpaceID(rawValue: 10), SpaceID(rawValue: 20), SpaceID(rawValue: 30)]
    )
    let ids: [CGDirectDisplayID: [CGWindowID]] = [1: [42]]
    let before = SpaceScan(displays: [1, 2], spaces: desktopSpaces, groups: ids)
    let added = SpaceScan(displays: [1, 2], spaces: created, groups: ids, previous: before)
    let restored = SpaceScan(displays: [1, 2], spaces: created, groups: ids, focus: 42, previous: added)
    let settled = SpaceScan(displays: [1, 2], spaces: created, groups: ids, focus: 42, previous: restored)
    func waiting(_ sample: SpaceScan) -> Bool {
        sample.needsConfirmation(
            committed: desktopSpaces, strips: [:], switching: false, stillAssigned: { _, _ in true }
        )
    }
    #expect(waiting(added))
    #expect(waiting(restored))
    #expect(!waiting(settled))
}

@Test func `polls confirm a disappearance even before a Space notification arrives`() {
    var strip = Strip()
    strip.arrange([1, 2], focused: 2, viewport: 800, settings: Settings())
    let strips = [desktopSpaces.key(for: 1): strip]
    let partial = SpaceScan(displays: [1], spaces: desktopSpaces, groups: [1: [1]])
    let repeated = SpaceScan(displays: [1], spaces: desktopSpaces, groups: [1: [1]], previous: partial)
    #expect(partial.needsConfirmation(
        committed: desktopSpaces, strips: strips, switching: false, stillAssigned: { _, _ in false }
    ))
    #expect(!repeated.needsConfirmation(
        committed: desktopSpaces, strips: strips, switching: false, stillAssigned: { _, _ in false }
    ))
}

@Test func `indicator uses the selected strip and keeps focus when a neighbor cannot resolve`() {
    var strip = Strip()
    strip.arrange([1, 2, 3, 4], focused: 3, viewport: 800, settings: Settings())
    let owners: [CGWindowID: pid_t] = [1: 11, 2: 12, 3: 13, 4: 14, 5: 15]
    let presentation = StripPresentation(display: 2, spaces: desktopSpaces, strip: strip, owners: owners)
    let apps: [pid_t: String] = [11: "a", 13: "c", 14: "d", 15: "another display"]
    #expect(presentation.space?.id == SpaceID(rawValue: 20))
    #expect(presentation.row { apps[$0] }.positions == ["a": -1, "c": 0, "d": 1])
    let empty = StripPresentation(display: 1, spaces: desktopSpaces, strip: nil, owners: owners)
    #expect(empty.row { apps[$0] }.positions.isEmpty)
}

@Test func `matching window IDs during a moving Space do not confirm a layout`() {
    let ids: [CGDirectDisplayID: [CGWindowID]] = [1: [1, 2]]
    var previous: SpaceScan?
    for (step, x) in [900, 600, 300, 0, 0].enumerated() {
        let sample = SpaceScan(
            displays: [1], spaces: desktopSpaces, groups: ids,
            frames: [1: CGRect(x: x, y: 0, width: 400, height: 600)], previous: previous
        )
        let waiting = sample.needsConfirmation(
            committed: desktopSpaces, strips: [:], switching: true, stillAssigned: { _, _ in false }
        )
        #expect(waiting == (step < 4))
        previous = sample
    }
}

@Test func `changing visible display areas during a Space switch delays confirmation`() {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let fullscreen = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 12, width: 1488, height: 958))
    let desktop = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 44, width: 1488, height: 850))
    let ids: [CGDirectDisplayID: [CGWindowID]] = [1: [1]]
    let first = SpaceScan(displays: [1], spaces: desktopSpaces, groups: ids, screens: [1: fullscreen])
    let changed = SpaceScan(
        displays: [1], spaces: desktopSpaces, groups: ids, screens: [1: desktop], previous: first
    )
    let confirmed = SpaceScan(
        displays: [1], spaces: desktopSpaces, groups: ids, screens: [1: desktop], previous: changed
    )
    #expect(first.needsConfirmation(
        committed: desktopSpaces, strips: [:], switching: true, stillAssigned: { _, _ in false }
    ))
    #expect(changed.needsConfirmation(
        committed: desktopSpaces, strips: [:], switching: true, stillAssigned: { _, _ in false }
    ))
    #expect(!confirmed.needsConfirmation(
        committed: desktopSpaces, strips: [:], switching: true, stillAssigned: { _, _ in false }
    ))
}

@Test func `temporary Space lookup failure cannot replace a known Space with zero`() {
    #expect(!DisplaySpaces.empty.isComplete(comparedTo: desktopSpaces, displays: [1, 2]))
    #expect(DisplaySpaces.empty.isComplete(comparedTo: .empty, displays: [1]))
    let partial = DisplaySpaces(active: desktopSpaces.active, live: [SpaceID(rawValue: 20)])
    #expect(!partial.isComplete(comparedTo: desktopSpaces, displays: [1, 2]))
}

@Test func `space transition glides directionally and settles cleanly`() {
    let first = SpaceInfo(id: SpaceID(rawValue: 10), index: 1, count: 3)
    let second = SpaceInfo(id: SpaceID(rawValue: 20), index: 2, count: 3)

    let forward = SpaceTransition(from: first, to: second)
    let backward = SpaceTransition(from: second, to: first)
    let neutral = SpaceTransition(from: first, to: first)
    #expect(forward.direction == 1)
    #expect(backward.direction == -1)
    #expect(neutral.direction == 0)

    #expect(forward.outgoing(at: 0) == SpaceTransition.Layer(offsetX: 0, scale: 1, opacity: 1))
    #expect(forward.incoming(at: 0).opacity == 0)
    #expect(forward.incoming(at: 0).offsetX > 0)

    for frame in 0 ... 30 {
        let progress = Double(frame) / 30
        let outgoing = forward.outgoing(at: progress)
        let incoming = forward.incoming(at: progress)
        #expect(abs(outgoing.opacity + incoming.opacity - 1) < 0.001)
        #expect(outgoing.offsetX == -backward.outgoing(at: progress).offsetX)
        #expect(incoming.offsetX == -backward.incoming(at: progress).offsetX)
        #expect(neutral.incoming(at: progress).scale == 1)
        #expect(neutral.outgoing(at: progress).scale == 1)
    }

    #expect(forward.outgoing(at: 0.6).opacity == 0)
    #expect(forward.outgoing(at: 0.6).offsetX < 0)
    #expect(forward.incoming(at: 0.6).opacity > 0.8)

    #expect(forward.incoming(at: 1) == SpaceTransition.Layer(offsetX: 0, scale: 1, opacity: 1))
}

@Test func `Space scans wait for animation and conflicting current IDs to settle`() {
    let entry: [String: Any] = [
        "Current Space": ["ManagedSpaceID": 20],
        "Spaces": [["id64": 10], ["id64": 20]]
    ]
    let expected = SpaceInfo(id: SpaceID(rawValue: 20), index: 2, count: 2)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 20), animating: true) == nil)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 10), animating: false) == nil)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 20), animating: false) == expected)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: nil, animating: false) == expected)
}

@Test func `direct Space lookup recovers a missing current ID only on its own display`() {
    let entry = ["Spaces": [["ManagedSpaceID": 10], ["ManagedSpaceID": 30, "type": 4]]]
    let expected = SpaceInfo(id: SpaceID(rawValue: 10), index: 1, count: 1)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 10), animating: false) == expected)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 20), animating: false) == nil)
    #expect(DisplaySpaces.settledSpace(entry: entry, directID: nil, animating: false) == nil)
}

@Test func `WindowServer Space arrays are managed and resolve the main display`() throws {
    // Explicit CF types make missing ownership annotations a compile error even on
    // headless machines where WindowServer cannot return a display list.
    let raw: CFArray? = copyManagedDisplaySpaces()
    guard let raw, CFArrayGetCount(raw) > 0 else { return }

    let display = CGMainDisplayID()
    let spaces = try #require(DisplaySpaces.current(for: [display]))
    let active = try #require(spaces.active[display])
    #expect(active.id.rawValue != 0)
    #expect(spaces.live.contains(active.id))
}

@MainActor
@Test func `empty Spaces animate the logo in both directions and never replay a pending lookup`() throws {
    var strip = Strip()
    strip.arrange([1, 2], focused: 1, viewport: 800, settings: Settings())
    let apps = StripPresentation(display: 1, spaces: desktopSpaces, strip: strip, owners: [1: 11, 2: 12])
    let empty = StripPresentation(display: 2, spaces: desktopSpaces, strip: nil, owners: [:])
    let indicator = StripIndicator(bundleID: { String($0) }, loadIcon: { id in
        id == "11" ? NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in true } : nil
    })
    indicator.refresh(apps)
    #expect(indicator.stack?.size == StripIndicator.imageSize)
    let logo = NSImage(size: StripIndicator.imageSize, flipped: false) { rect in
        NSColor.black.setFill()
        rect.insetBy(dx: 12, dy: 5).fill()
        return true
    }
    logo.isTemplate = true
    indicator.logo = logo
    indicator.refresh(empty, switching: true)
    let animated = NSScreen.main != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    // The test app is transparent. The logo enters from the right and exits
    // to the right on the reverse switch, past its resting edge at x = 20.
    func checkLogo(at progress: Double) throws {
        indicator.advance(to: progress)
        let data = try #require(indicator.stack?.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        let pixel = try #require(bitmap.colorAt(x: 21 * bitmap.pixelsWide / 32, y: bitmap.pixelsHigh / 2))
        #expect(pixel.alphaComponent > 0.1)
    }

    if animated {
        try checkLogo(at: 0.5)
    }
    indicator.advance(to: 1)
    #expect(indicator.stack == nil)
    indicator.retryMissingIcons()
    #expect(indicator.space == empty.space)
    #expect(indicator.stack == nil)
    indicator.refresh(apps, switching: true)

    if animated {
        try checkLogo(at: 0.25)
    }
    indicator.advance(to: 1)
    #expect(indicator.stack != nil)
    indicator.clear()
}

@MainActor
@Test func `a delayed icon on a new Space recovers without a new desktop snapshot`() {
    var strip = Strip()
    strip.arrange([1], focused: 1, viewport: 800, settings: Settings())
    let newSpaces = DisplaySpaces(
        active: [1: SpaceInfo(id: SpaceID(rawValue: 30), index: 3, count: 3)],
        live: [SpaceID(rawValue: 10), SpaceID(rawValue: 20), SpaceID(rawValue: 30)]
    )
    let apps = StripPresentation(display: 1, spaces: newSpaces, strip: strip, owners: [1: 11])
    var lookups = 0
    let indicator = StripIndicator(bundleID: { String($0) }, loadIcon: { _ in
        lookups += 1
        return lookups == 1 ? nil : NSImage(size: NSSize(width: 18, height: 18))
    })
    indicator.refresh(StripPresentation(display: 1, spaces: desktopSpaces, strip: nil, owners: [:]))
    indicator.refresh(apps, switching: true)
    #expect(indicator.stack == nil)
    indicator.retryMissingIcons()
    #expect(indicator.stack != nil)
    #expect(indicator.space?.id == SpaceID(rawValue: 30))
    indicator.retryMissingIcons()
    #expect(lookups == 2)
}

@Test func `native full screen retains its Space ID without a desktop direction`() throws {
    let entry = ["Spaces": [["id64": 10], ["id64": 20], ["id64": 30, "type": 4]]]
    let full = try #require(DisplaySpaces.settledSpace(entry: entry, directID: SpaceID(rawValue: 30), animating: false))
    let desktop = try #require(DisplaySpaces.settledSpace(
        entry: entry,
        directID: SpaceID(rawValue: 20),
        animating: false
    ))
    #expect(full.id == SpaceID(rawValue: 30))
    #expect(full.isFullscreen)
    #expect(full.label == "Full Screen")
    #expect(desktop.label == "Desktop 2 of 2")
    #expect(SpaceTransition(from: desktop, to: full).direction == 0)
    #expect(SpaceTransition(from: full, to: desktop).direction == 0)
}

@Test func `a missing display UUID can only use a shared Main entry`() {
    let shared = ["Main": ["Display Identifier": "Main"]]
    var separate = shared
    separate["A"] = ["Display Identifier": "A"]
    #expect(DisplaySpaces.displayEntry(uuid: nil, entries: shared) != nil)
    #expect(DisplaySpaces.displayEntry(uuid: "B", entries: separate) == nil)
    #expect(DisplaySpaces.displayEntry(uuid: "A", entries: separate)?["Display Identifier"] as? String == "A")
}
