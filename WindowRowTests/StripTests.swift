import Testing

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
    let settings = Settings(columnWidth: 700)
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

@Test func `configuration defaults and validation`() throws {
    #expect(try Settings.parse("[layout]\ncolumn_width = \"50%\"") == Settings())
    for invalid in [
        "poll_interval_ms = 0", "layout.gap = -1", "[layout]\npadding = 129",
        "layout.column_width = 63", "layout.gpa = 10", "[layout]\ngap=1\ngap=2"
    ] {
        #expect(throws: (any Error).self) { try Settings.parse(invalid) }
    }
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
    #expect(frame.minX == 2399)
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

@Test func `side windows enter without jumping across the padding`() {
    let screen = DisplayArea(
        bounds: .init(x: 0, y: 0, width: 1200, height: 900),
        viewport: .init(x: 12, y: 40, width: 1176, height: 848)
    )
    for start in [-594, 1175] {
        let positions = (start ... start + 13).map { screen.frame(offset: $0, width: 582).minX }
        for (before, after) in zip(positions, positions.dropFirst()) {
            #expect((0 ... 1).contains(after - before))
        }
    }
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
    let settings = Settings(columnWidth: 500)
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
    let settings = Settings(columnWidth: 700)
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
    let settings = Settings(columnWidth: 400)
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
    #expect(strip.order == [1, 3, 2])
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
