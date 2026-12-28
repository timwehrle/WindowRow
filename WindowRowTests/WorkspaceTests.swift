import CoreGraphics
import Foundation
import Testing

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
    active: [1: SpaceInfo(id: 10, index: 1, count: 2), 2: SpaceInfo(id: 20, index: 2, count: 2)],
    live: [10, 20]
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

@Test func `switching again restarts confirmation even when both Spaces are empty`() {
    let first = SpaceScan(displays: [1], spaces: desktopSpaces, groups: [:])
    let other = DisplaySpaces(active: [1: SpaceInfo(id: 20, index: 2, count: 2)], live: [10, 20])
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
    #expect(presentation.space?.id == 20)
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

@Test func `temporary Space lookup failure cannot replace a known Space with zero`() {
    #expect(!DisplaySpaces.empty.isComplete(comparedTo: desktopSpaces, displays: [1, 2]))
    #expect(DisplaySpaces.empty.isComplete(comparedTo: .empty, displays: [1]))
    let partial = DisplaySpaces(active: desktopSpaces.active, live: [20])
    #expect(!partial.isComplete(comparedTo: desktopSpaces, displays: [1, 2]))
}

@Test func `space transition glides directionally and settles cleanly`() {
    let first = SpaceInfo(id: 10, index: 1, count: 3)
    let second = SpaceInfo(id: 20, index: 2, count: 3)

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

@Test func `WindowServer Space arrays are managed and resolve the main display`() throws {
    // Explicit CF types make missing ownership annotations a compile error even on
    // headless machines where WindowServer cannot return a display list.
    let raw: CFArray? = copyManagedDisplaySpaces()
    guard let raw, CFArrayGetCount(raw) > 0 else { return }

    let display = CGMainDisplayID()
    let spaces = DisplaySpaces.current(for: [display])
    let active = try #require(spaces.active[display])
    #expect(active.id != 0)
    #expect(spaces.live.contains(active.id))
}
