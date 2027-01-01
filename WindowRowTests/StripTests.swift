import CoreGraphics
import Testing
@testable import WindowRow

private extension Strip {
    var positions: [UInt32: Int] {
        Dictionary(
            uniqueKeysWithValues: order.enumerated().map {
                ($0.element, leftEdge(at: $0.offset, scrollOffset: scroll))
            }
        )
    }
}

@Test func `focus scrolls without reordering and closed windows leave no gap`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(700))
    let initial = strip.arrange([1, 2, 3], focused: 1, viewport: 1440, settings: settings)
    #expect(initial.positions == [1: 0, 2: 712, 3: 1424])
    let scrolled = strip.arrange([3, 1, 2], focused: 3, viewport: 1440, settings: settings)
    #expect(scrolled.positions == [1: -684, 2: 28, 3: 740])
    let closed = strip.arrange([3, 2], focused: nil, viewport: 1440, settings: settings)
    #expect(closed.positions == [2: 0, 3: 712])
}

@Test func `resizing keeps columns aligned`() {
    var strip = Strip()
    let initial = strip.arrange([1, 2, 3], focused: 3, viewport: 1012, settings: Settings())
    #expect(initial.width(of: 1) == 500)
    #expect(initial.positions == [1: -512, 2: 0, 3: 512])
    let resized = strip.arrange([1, 2, 3], focused: 2, viewport: 2012, settings: Settings())
    #expect(resized.positions == [1: -1012, 2: 0, 3: 1012])
}

@Test func `dragging uses the scrolled slot and persists after release`() {
    var strip = Strip()
    let settings = Settings()
    _ = strip.arrange([1, 2, 3], focused: 3, viewport: 1012, settings: settings)
    let drag = strip.arrange(
        [4, 1, 2, 3], focused: 4, viewport: 1012, settings: settings, drag: (4, 200)
    )
    #expect(drag.positions == [1: -512, 4: 0, 2: 512, 3: 1024])
    let dropped = strip.arrange([1, 2, 3, 4], focused: 4, viewport: 1012, settings: settings)
    #expect(dropped.positions == drag.positions)
}

@Test func `fixed width fits narrow displays`() throws {
    let settings = try Settings.parse("[layout]\ncolumn_width = 500\ngap = 10 # points")
    var strip = Strip()
    let wide = strip.arrange([1, 2], focused: 2, viewport: 1000, settings: settings)
    #expect(wide.positions == [1: -10, 2: 500])
    let narrow = strip.arrange([2, 1], focused: 2, viewport: 400, settings: settings)
    #expect(narrow.width(of: 2) == 400)
    #expect(narrow.positions == [1: -510, 2: 0])
}

@Test func `manual scroll survives polling until focus changes`() {
    var strip = Strip()
    let ids: [UInt32] = [1, 2, 3, 4]
    let settings = Settings()
    _ = strip.arrange(ids, focused: 1, viewport: 1012, settings: settings)
    strip.pan(by: 200)
    let moved = strip
    #expect(moved.positions[1] == -200)
    let poll = strip.arrange(ids, focused: 1, viewport: 1012, settings: settings)
    #expect(poll.positions == moved.positions)
    strip.pan(by: 2000)
    let right = strip
    #expect(right.positions[4] == 512)
    let changed = strip.arrange(ids, focused: 2, viewport: 1012, settings: settings)
    #expect(changed.positions[2] == 0)
    strip.pan(by: -2000)
    let left = strip
    #expect(left.positions[1] == 0)
}

@Test func `parking uses physical edges and keeps windows discoverable`() {
    let screen = DisplayArea(
        bounds: .init(x: 0, y: 0, width: 1200, height: 900),
        viewport: .init(x: 80, y: 40, width: 1108, height: 848)
    )
    let left = screen.frame(offset: -560, width: 548)
    let right = screen.frame(offset: 1120, width: 548)
    #expect(left.maxX == 1)
    #expect(right.minX == 1199)
    #expect(!left.intersects(screen.viewport))
    #expect(!right.intersects(screen.viewport))
    #expect(screen.frame(offset: -150, width: 548).minX == -70)
}

@Test func `parked window avoids neighboring display`() {
    let screen = DisplayArea(
        bounds: .init(x: 1200, y: 0, width: 1200, height: 900),
        viewport: .init(x: 1212, y: 40, width: 1176, height: 848),
        neighbors: [.init(x: 0, y: 0, width: 1200, height: 900)]
    )
    let frame = screen.frame(offset: -594, width: 582)
    #expect(frame.minY == 899)
    #expect(!frame.intersects(screen.viewport))
    #expect(!frame.intersects(screen.neighbors[0]))
}

@Test func `cycling follows column order across activation drag and close`() {
    var strip = Strip()
    #expect(strip.neighbor(of: nil, steps: 1) == nil)
    strip.arrange([7, 4, 9], focused: 7, viewport: 1012, settings: Settings())
    #expect(strip.neighbor(of: 7, steps: -1) == 9)
    #expect(strip.neighbor(of: 9, steps: 1) == 7)
    #expect(strip.neighbor(of: 7, steps: 5) == 9)
    strip.arrange([4, 9, 7], focused: 4, viewport: 1012, settings: Settings())
    #expect(strip.scroll == 0)
    #expect(strip.neighbor(of: nil, steps: 1) == 9)
    strip.arrange([9, 7, 4], focused: 9, viewport: 1012, settings: Settings())
    #expect(strip.scroll == 512)
    strip.arrange([9, 7, 4], focused: 9, viewport: 1012, settings: Settings(), drag: (9, -500))
    #expect(strip.neighbor(of: 9, steps: 1) == 7)
    strip.arrange([4, 9], focused: 9, viewport: 1012, settings: Settings())
    #expect(strip.neighbor(of: 9, steps: 1) == 4)
}

@Test func `wide insets blend into parking without a jump`() {
    let screen = DisplayArea(
        bounds: .init(x: -1200, y: 0, width: 1200, height: 900),
        viewport: .init(x: -1120, y: 40, width: 1040, height: 848), gap: 0
    )
    for start in [-520, 860] {
        let positions = (start ... start + 180).map { screen.frame(offset: $0, width: 520).minX }
        for (before, after) in zip(positions, positions.dropFirst()) {
            #expect((0 ... 2).contains(after - before))
        }
    }
    #expect(screen.frame(offset: -520, width: 520).maxX == -1199)
    #expect(screen.frame(offset: 1040, width: 520).minX == -1)
}

@Test func `right edge shares width with the next column and survives polling`() {
    var strip = Strip()
    let settings = Settings()
    let ids: [UInt32] = [1, 2, 3, 4]
    strip.arrange(ids, focused: 1, viewport: 1012, settings: settings)
    for width in [540, 620, 620] {
        strip.arrange(
            ids, focused: 1, viewport: 1012, settings: settings,
            resize: .init(id: 1, edge: .right, width: width)
        )
        #expect(strip.width(of: 1) == width)
        #expect(strip.width(of: 2) == 1000 - width)
        #expect(strip.positions == [1: 0, 2: width + 12, 3: 1024, 4: 1536])
    }

    strip.arrange([2, 1, 3, 4], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.width(of: 2) == 380)
    #expect(strip.positions[2] == 632)
    strip.pan(by: 3000)
    #expect(strip.positions[4] == 512)
}

@Test func `left edge adjusts only the previous column on a scrolled strip`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(500))
    let ids: [UInt32] = [1, 2, 3, 4]
    strip.arrange(ids, focused: 3, viewport: 1012, settings: settings)
    strip.arrange(
        ids, focused: 3, viewport: 1012, settings: settings,
        resize: .init(id: 3, edge: .left, width: 400)
    )
    #expect(ids.map(strip.width) == [500, 600, 400, 500])
    #expect(strip.positions == [1: -512, 2: 0, 3: 612, 4: 1024])

    strip.arrange(ids, focused: 4, viewport: 1012, settings: settings)
    #expect(strip.positions[4] == 512)
    strip.arrange(ids, focused: 2, viewport: 1012, settings: settings)
    #expect(strip.positions[2] == 0)
}

@Test func `divider respects minimum widths and an outer edge can resize alone`() {
    var strip = Strip()
    let settings = Settings()
    strip.arrange(
        [1, 2], focused: 1, viewport: 1012, settings: settings,
        resize: .init(id: 1, edge: .right, width: 999)
    )
    #expect(strip.width(of: 1) == 936)
    #expect(strip.width(of: 2) == 64)
    strip.arrange(
        [1], focused: 1, viewport: 1012, settings: settings,
        resize: .init(id: 1, edge: .right, width: 800)
    )
    #expect(strip.width(of: 1) == 800)
    strip.arrange([1, 2], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.width(of: 2) == 500)
    #expect(strip.positions == [1: -300, 2: 512])
}

@Test func `reordering unequal columns keeps the dragged width and a stable slot`() {
    var strip = Strip()
    let settings = Settings()
    let ids: [UInt32] = [1, 2]
    strip.arrange(
        ids, focused: 1, viewport: 1012, settings: settings,
        resize: .init(id: 1, edge: .right, width: 300)
    )
    for _ in 0 ..< 2 {
        strip.arrange(ids, focused: 1, viewport: 1012, settings: settings, drag: (1, 600))
        #expect(strip.positions == [2: 0, 1: 712])
        #expect(strip.width(of: 1) == 300)
    }
}

@Test func `scrolling keeps partial focus then selects the most visible column without snapping`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(700))
    strip.arrange([1, 2, 3], focused: 1, viewport: 900, settings: settings)
    strip.pan(by: 699)
    #expect(strip.settleFocus(current: 1, viewport: 900) { _ in true } == nil)
    strip.pan(by: 201)
    #expect(strip.settleFocus(current: 1, viewport: 900) { _ in true } == 2)
    strip.arrange([2, 1, 3], focused: 2, viewport: 900, settings: settings)
    #expect(strip.scroll == 900)
}

@Test func `scrolling does not override an external change of focus`() {
    var strip = Strip()
    strip.arrange([1, 2, 3], focused: 1, viewport: 1012, settings: Settings())
    strip.pan(by: 512)
    #expect(strip.settleFocus(current: 3, viewport: 1012) { _ in true } == nil)
}

@Test func `temporarily absent windows keep slots and widths without leaving gaps`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(400))
    strip.arrange(
        [1, 2, 3], focused: 1, viewport: 900, settings: settings,
        resize: Strip.Resize(id: 2, edge: .right, width: 450)
    )
    for _ in 0 ..< 10 {
        strip.arrange([3, 1], focused: 1, viewport: 900, settings: settings, retainMissing: { $0 == 2 })
        #expect(strip.positions == [1: 0, 3: 412])
        #expect(strip.neighbor(of: 1, steps: 1) == 3)
    }
    strip.arrange([3, 1, 2], focused: 1, viewport: 900, settings: settings)
    #expect(strip.order == [1, 2, 3])
    #expect(strip.width(of: 2) == 450)

    strip.arrange([1, 3], focused: 1, viewport: 900, settings: settings)
    strip.arrange([1, 2, 3], focused: 1, viewport: 900, settings: settings)
    #expect(strip.order == [1, 2, 3])
    #expect(strip.width(of: 2) == 400)
}

@Test func `focus scrolling stops at the edges while keyboard cycling wraps`() {
    var strip = Strip()
    strip.arrange([1, 2, 3], focused: 2, viewport: 900, settings: Settings())
    #expect(strip.neighbor(of: nil, steps: 1, wrapping: false) == 3)
    #expect(strip.neighbor(of: 1, steps: -1, wrapping: false) == nil)
    #expect(strip.neighbor(of: 3, steps: 1, wrapping: false) == nil)
    #expect(strip.neighbor(of: 3, steps: 1) == 1)
    #expect(strip.neighbor(of: 2, steps: -5, wrapping: false) == 1)
    #expect(strip.neighbor(of: 1, steps: 1, wrapping: false) { $0 != 2 } == 3)
    #expect(strip.neighbor(of: 2, steps: 1, wrapping: false) { $0 == 1 } == nil)
}

@Test func `width presets wrap both ways and keep the focused column visible`() {
    let settings = Settings()
    var strip = Strip()
    let ids: [UInt32] = [1, 2, 3]
    strip.arrange(ids, focused: 2, viewport: 1012, settings: settings)
    for (increase, expected) in [
        (true, 671), (true, 1012), (true, 329), (false, 1012), (false, 671), (false, 500)
    ] {
        strip.cycleWidth(of: 2, increasing: increase, settings: settings)
        strip.arrange(ids, focused: 2, viewport: 1012, settings: settings)
        #expect(ids.map(strip.width) == [500, expected, 500])
        let left = strip.leftEdge(at: 1, scrollOffset: strip.scroll)
        #expect(left >= 0 && left + expected <= 1012)
    }
}

@Test func `custom steps start from manual widths and respect application limits`() {
    var settings = Settings()
    settings.preferredWidths = [25, 50, 75, 100]
    var strip = Strip()
    strip.arrange(
        [1, 2],
        focused: 1,
        viewport: 1012,
        settings: settings,
        resize: .init(id: 1, edge: .right, width: 420)
    )
    var smaller = strip
    smaller.cycleWidth(of: 1, increasing: false, settings: settings)
    #expect(smaller.width(of: 1) == 244)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    #expect(strip.width(of: 1) == 500)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    #expect(strip.width(of: 1) == 756)
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings, constrainedWidth: { id, requested in
        id == 1 && requested == 756 ? 600 : nil
    })
    #expect(strip.requestedWidth(of: 1) == 756)
    #expect(strip.width(of: 1) == 600)
    #expect(strip.positions[2] == 612)
    #expect(strip.width(of: 2) == 580)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    #expect(strip.width(of: 1) == 1012)
}

@Test func `full width recovers after a delayed app response and follows display changes`() {
    let settings = Settings(gap: 6)
    var strip = Strip()
    strip.arrange([1, 2], focused: 2, viewport: 2548, settings: settings)
    for _ in 0 ..< 2 {
        strip.cycleWidth(of: 2, increasing: true, settings: settings)
    }
    let delayed = CGRect(x: 65, y: 0, width: 2489, height: 900)
    let full = CGRect(x: 6, y: 0, width: 2548, height: 900)
    var placement = WindowPlacement(frame: delayed)
    for (tick, response) in [delayed, delayed, full].enumerated() {
        _ = placement.move(to: full, now: Double(tick), setSize: { _ in .success }, setPosition: { _ in .success })
        placement.observe(response)
        strip.arrange([1, 2], focused: 2, viewport: 2548, settings: settings, constrainedWidth: { _, requested in
            placement.constrainedWidth(for: requested)
        })
        #expect(strip.requestedWidth(of: 2) == 2548)

        if tick == 1 { #expect(strip.width(of: 2) == 2489) }
    }
    #expect(strip.width(of: 2) == 2548)
    #expect(strip.positions[2] == 0)
    strip.arrange([1, 2], focused: 2, viewport: 2000, settings: settings)
    #expect(strip.width(of: 2) == 2000)
    #expect(strip.positions[2] == 0)
}

@Test func `manual width is bounded on smaller screens and restored on return`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(400))
    strip.arrange(
        [1],
        focused: 1,
        viewport: 1400,
        settings: settings,
        resize: .init(id: 1, edge: .right, width: 900)
    )
    strip.arrange([1], focused: 1, viewport: 700, settings: settings)
    #expect(strip.width(of: 1) == 700)
    strip.arrange([1], focused: 1, viewport: 1400, settings: settings)
    #expect(strip.width(of: 1) == 900)
}

@Test func `thirds recompute after a gap change and cycling uses the updated list`() {
    var strip = Strip()
    var settings = Settings(gap: 6)
    strip.arrange([1, 2], focused: 1, viewport: 1200, settings: settings)
    strip.cycleWidth(of: 1, increasing: false, settings: settings)
    strip.cycleWidth(of: 2, increasing: true, settings: settings)
    settings.gap = 13
    strip.arrange([1, 2], focused: 1, viewport: 1400, settings: settings)
    #expect(strip.width(of: 1) == 458)
    #expect(strip.positions[2] == 471)
    #expect(strip.width(of: 2) == 929)
    settings.preferredWidths = [25, 50, 75]
    strip.cycleWidth(of: 2, increasing: true, settings: settings)
    #expect(strip.width(of: 2) == 1046)
}

@Test func `automatic columns use the confirmed app width for spacing and the end of the strip`() {
    let settings = Settings(gap: 6)
    var strip = Strip()
    let capped = CGRect(x: 0, y: 0, width: 740, height: 1398)
    let target = CGRect(x: 0, y: 0, width: 1271, height: 1398)
    var placement = WindowPlacement(frame: capped)
    strip.arrange([1, 2, 3], focused: 3, viewport: 2548, settings: settings)
    for tick in 0 ..< 2 {
        _ = placement.move(to: target, now: Double(tick), setSize: { _ in .success }, setPosition: { _ in .success })
        placement.observe(capped)
    }
    func arrange(_ ids: [UInt32]) {
        strip.arrange(ids, focused: 3, viewport: 2548, settings: settings, constrainedWidth: { id, requested in
            id == 3 ? placement.constrainedWidth(for: requested) : nil
        })
    }
    arrange([1, 2, 3])
    #expect(strip.width(of: 3) == 740)
    #expect(strip.requestedWidth(of: 3) == 1271)
    #expect(strip.positions[3] == 1808)
    arrange([1, 2, 3, 4])
    #expect(strip.positions[3] == 1808)
    #expect(strip.positions[4] == 2554)
    placement.observe(target)
    arrange([1, 2, 3, 4])
    #expect(strip.width(of: 3) == 1271)
    #expect(strip.positions[3] == 1277)
}

@Test func `rapid focus reversal stops when the selected window is already visible`() {
    var strip = Strip()
    let ids: [UInt32] = [1, 2, 3, 4]
    strip.arrange(ids, focused: 1, viewport: 1012, settings: Settings())
    strip.select(4, from: 0)
    #expect(strip.scroll == 1024)

    // The animation has only drawn 200 points of the previous request.
    strip.select(2, from: 200)
    #expect(strip.focus == 2)
    #expect(strip.scroll == 200)
    strip.select(3, from: 200)
    #expect(strip.scroll == 512)
    strip.select(1, from: 300)
    #expect(strip.scroll == 0)
}

@Test func `focus navigation preserves a capped column and reveals the next window`() {
    var strip = Strip()
    strip.arrange(
        [1, 2, 3],
        focused: 1,
        viewport: 2548,
        settings: Settings(gap: 6),
        constrainedWidth: { id, _ in id == 2 ? 740 : nil }
    )
    strip.select(3, from: 0)
    #expect(strip.positions == [1: -746, 2: 531, 3: 1277])
    strip.select(2, from: 746)
    #expect(strip.scroll == 746)
    #expect(strip.width(of: 2) == 740)
}

@Test func `edge focus, reordering, full-width toggle, and centering work on the strip`() {
    var strip = Strip()
    let settings = Settings()
    strip.arrange([1, 2, 3, 4], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.edge(first: true) == 1)
    #expect(strip.edge(first: false) == 4)
    #expect(strip.edge(first: true) { $0 != 1 } == 2)

    let movedRight = strip.move(2, by: 1)
    #expect(movedRight)
    #expect(strip.order == [1, 3, 2, 4])
    let movedPastEnd = strip.move(4, by: 1)
    #expect(!movedPastEnd)

    strip.toggleFullWidth(of: 2)
    #expect(strip.width(of: 2) == 1012)
    strip.toggleFullWidth(of: 2)
    #expect(strip.width(of: 2) == 500)

    strip.center(3)
    #expect(strip.positions[3] == 256)
}

@Test func `new windows open next to the focused window`() {
    var strip = Strip()
    let settings = Settings()
    strip.arrange([1, 2, 3, 4], focused: 2, viewport: 1012, settings: settings)
    strip.arrange([5, 1, 2, 3, 4], focused: 5, viewport: 1012, settings: settings)
    #expect(strip.order == [1, 2, 5, 3, 4])
}

@Test func `a single narrower window centers in the viewport`() {
    var strip = Strip()
    let settings = Settings()
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == 500)
    #expect(strip.positions == [1: 256])
    strip.arrange([1, 2], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.positions == [1: 0, 2: 512])
}

@Test func `dragging a window edge does not resize an offscreen neighbor`() {
    var strip = Strip()
    let settings = Settings()
    let ids: [UInt32] = [1, 2, 3]
    strip.arrange(ids, focused: 2, viewport: 1012, settings: settings)
    strip.arrange(
        ids, focused: 2, viewport: 1012, settings: settings,
        resize: .init(id: 2, edge: .right, width: 650)
    )
    #expect(strip.width(of: 2) == 650)
    #expect(strip.width(of: 3) == 500)
}

@Test func `initial layout adopts existing preset widths but tiles new windows to default`() {
    let settings = Settings(gap: 6)
    var strip = Strip()
    let existing: [UInt32: Int] = [1: 2548, 2: 1694, 3: 920]
    strip.arrange(
        [1, 2, 3],
        focused: 1,
        viewport: 2548,
        settings: settings,
        initialWidth: { existing[$0] }
    )
    #expect(strip.width(of: 1) == 2548)
    #expect(strip.width(of: 2) == 1697)
    #expect(strip.width(of: 3) == 1271)

    // Newly opened windows on an active strip still start at the default width.
    strip.arrange(
        [1, 2, 3, 4],
        focused: 4,
        viewport: 2548,
        settings: settings,
        initialWidth: { $0 == 4 ? 2548 : nil }
    )
    #expect(strip.width(of: 4) == 1271)
}

@Test func `closing a window during a drag cannot transfer its divider to another window`() {
    let settings = Settings()
    for remaining: [UInt32] in [[2, 3], [1, 3]] {
        var strip = Strip()
        strip.arrange([1, 2, 3], focused: 2, viewport: 1012, settings: settings)
        let dragged: UInt32 = remaining.contains(2) ? 2 : 1
        strip.arrange(
            remaining, focused: dragged, viewport: 1012, settings: settings,
            resize: .init(id: dragged, edge: .right, width: 650)
        )
        #expect(strip.width(of: dragged) == 650)
        #expect(strip.width(of: 3) == 500)
    }
}

@Test func `automatic fill temporarily covers the preferred width while a neighbor is hidden`() throws {
    let settings = try Settings.parse("[layout]\nfill_single_window = true")
    #expect(settings.changesLayout(from: Settings()))
    var strip = Strip()
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    let preferred = strip.width(of: 1)
    #expect(preferred == 671)

    strip.arrange([1], focused: 1, viewport: 1012, settings: settings, retainMissing: { $0 == 2 })
    #expect(strip.width(of: 1) == 1012)
    #expect(strip.positions == [1: 0])
    strip.arrange([2, 1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == preferred)
    #expect(strip.order == [1, 2])
}

@Test func `a lone window respects app limits and does not adopt automatic fill on launch`() {
    var settings = Settings()
    settings.fillSingleWindow = true
    var strip = Strip()
    strip.arrange(
        [1], focused: 1, viewport: 1012, settings: settings,
        constrainedWidth: { _, width in min(740, width) }, initialWidth: { _ in 1012 }
    )
    #expect(strip.requestedWidth(of: 1) == 1012)
    #expect(strip.width(of: 1) == 740)
    #expect(strip.positions == [1: 136])
    settings.fillSingleWindow = false
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == 500)
}

@Test func `explicit resizing overrides fill across polls until the window is alone again`() {
    var settings = Settings()
    settings.fillSingleWindow = true
    var strip = Strip()
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    strip.toggleFullWidth(of: 1)
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == 500)
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings)
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == 1012)
    strip.cycleWidth(of: 1, increasing: false, settings: settings)
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.width(of: 1) == 671)
    strip.arrange([2], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.width(of: 2) == 1012)
    strip.arrange(
        [2],
        focused: 2,
        viewport: 1012,
        settings: settings,
        resize: .init(id: 2, edge: .right, width: 650)
    )
    strip.arrange([2], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.width(of: 2) == 650)
}

@Test func `selecting a Mission Control preview reveals focus after a manual pan`() {
    var strip = Strip()
    let ids: [CGWindowID] = [1, 2, 3, 4]
    let settings = Settings()
    strip.arrange(ids, focused: 1, viewport: 1012, settings: settings)
    strip.pan(by: 200)
    #expect(strip.positions[1] == -200)
    strip.arrange(ids, focused: 1, revealFocus: true, viewport: 1012, settings: settings)
    #expect(strip.positions[1] == 0)
    strip.arrange(ids, focused: 4, revealFocus: true, viewport: 1012, settings: settings)
    #expect(strip.focus == 4)
    #expect(strip.positions[4] == 512)
}
