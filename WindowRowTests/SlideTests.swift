import QuartzCore
import Testing

@Test func `slide uses elapsed time and settles after dropped frames`() {
    var fast = Slide(at: 0)
    fast.aim(at: 800, now: 1, animated: true)
    var slow = fast
    for tick in 1 ... 10 { fast.advance(to: 1 + Double(tick) / 120) }
    slow.advance(to: 1 + 5.0 / 60)
    #expect(fast.position == slow.position)
    #expect((1 ..< 800).contains(fast.position))
    fast.advance(to: 1.4)
    #expect(fast.position == 800)
    #expect(!fast.moving)
}

@Test func `keyboard motion covers more ground early and lands gently`() {
    var slide = Slide(at: 0)
    slide.aim(at: 800, now: 0, animated: true)
    slide.advance(to: 0.045)
    let firstQuarter = slide.position
    slide.advance(to: 0.09)
    #expect(slide.position > 440)
    slide.advance(to: 0.135)
    #expect(800 - slide.position < firstQuarter)
    slide.advance(to: 0.18)
    #expect(slide.position == 800)
}

@Test func `reversing mid slide preserves position and direct input takes over`() {
    var slide = Slide(at: 0)
    slide.aim(at: 600, now: 0, animated: true)
    slide.advance(to: 0.045)
    let halfway = slide.position
    slide.aim(at: 0, now: 0.045, animated: true)
    #expect(slide.position == halfway)
    slide.advance(to: 0.075)
    #expect(slide.position < halfway && slide.position > 0)
    slide.aim(at: 123, now: 0.08, animated: false)
    #expect(slide.position == 123)
    #expect(!slide.moving)
}

@MainActor
@Test func `scrolling requests 120 hz within display limits`() {
    let standard = WindowManager.frameRate(for: 60)
    #expect(standard.preferred == 60)
    #expect(standard.maximum == 60)
    let promotion = WindowManager.frameRate(for: 120)
    #expect(promotion.minimum == 120)
    #expect(promotion.preferred == 120)
    let faster = WindowManager.frameRate(for: 144)
    #expect(faster.preferred == 120)
    #expect(faster.maximum == 144)
}

@Test func `continuous wheel input makes progress on every frame`() {
    var slide = Slide(at: 0)
    for tick in 1 ... 12 {
        let now = Double(tick) / 120
        let previous = slide.position
        slide.scroll(to: tick * 60, frameStart: now - 1.0 / 120, animated: true)
        slide.advance(to: now)
        #expect(slide.position > previous)
    }
    slide.advance(to: 0.21)
    #expect(slide.position == 720)
}

@Test func `wheel ticks blend without a burst on the first frame or a pause on retarget`() {
    var slide = Slide(at: 0)
    var positions = [0]
    for frame in 1 ... 18 {
        let start = Double(frame - 1) / 120

        if frame == 1 || frame == 6 {
            slide.scroll(to: frame == 1 ? 60 : 120, frameStart: start, animated: true)
        }
        slide.advance(to: Double(frame) / 120)
        positions.append(slide.position)
    }
    let changes = zip(positions.dropFirst(), positions).map(-)
    #expect(changes[0] > 0 && changes[0] < changes[3])
    #expect(abs(changes[5] - changes[4]) <= 3)
    #expect(changes.allSatisfy { $0 >= 0 })
    #expect(slide.position == 120)
}

@Test func `wheel reversal drops forward momentum and direct input takes over`() {
    var slide = Slide(at: 0)
    slide.scroll(to: 240, frameStart: 0, animated: true)
    slide.advance(to: 0.04)
    let before = slide.position
    slide.scroll(to: 0, frameStart: 0.04, animated: true)
    slide.advance(to: 0.05)
    #expect(slide.position < before && slide.position > 0)
    slide.scroll(to: 37, frameStart: 0.05, animated: false)
    #expect(slide.position == 37)
    #expect(!slide.moving)
}

@Test func `repeated keyboard navigation preserves speed across a new destination`() {
    var slide = Slide(at: 0)
    slide.aim(at: 600, now: 0, animated: true)
    slide.advance(to: 0.059)
    let before = slide.position
    slide.advance(to: 0.060)
    let boundary = slide.position
    slide.aim(at: 1200, now: 0.060, animated: true)
    slide.advance(to: 0.061)
    #expect(abs((slide.position - boundary) - (boundary - before)) <= 2)
    slide.advance(to: 0.25)
    #expect(slide.position == 1200)
}

@Test func `outgoing window eases away from the screen edge in both directions`() {
    let area = DisplayArea(
        bounds: CGRect(x: 0, y: 0, width: 1624, height: 900),
        viewport: CGRect(x: 12, y: 36, width: 1600, height: 852)
    )
    for direction in [-1, 1] {
        var slide = Slide(at: 0)
        slide.aim(at: direction * 806, now: 0, animated: true)
        let origin = direction > 0 ? 0 : 806
        var widths: [CGFloat] = []
        for tick in 0 ... 12 {
            slide.advance(to: Double(tick) / 60)
            let frame = area.frame(offset: origin - slide.position, width: 794)
            widths.append(area.bounds.intersection(frame).width)
        }
        let changes = zip(widths, widths.dropFirst()).map(-)
        #expect(changes[0] < 40)
        #expect(changes.allSatisfy { (0 ... 120).contains($0) })
        #expect(widths.last == 1)
    }
}

@Test func `focus slides survive delayed display startup and slow window writes`() {
    var slide = Slide(at: 0)
    slide.aim(at: 800, now: 0, animated: true)
    var previous = 0
    for time in [0.10, 0.12, 0.21, 0.30] {
        slide.advance(to: time, frameStart: time - 1.0 / 60)
        #expect(slide.position > previous)
        #expect(slide.position - previous < 120)
        previous = slide.position
    }
    for tick in 1 ... 12 {
        let start = 0.30 + Double(tick - 1) / 60
        slide.advance(to: start + 1.0 / 60, frameStart: start)
    }
    #expect(slide.position == 800)
    #expect(!slide.moving)
}

@Test func `release animates only the shared edge and reaches the exact neighbor frame`() throws {
    let area = CGRect(x: 0, y: 0, width: 1012, height: 600)
    let screen = DisplayArea(bounds: area, viewport: area)
    for edge in [Strip.Resize.Edge.left, .right] {
        let right = edge == .right
        let resize = Strip.Resize(id: right ? 1 : 2, edge: edge, width: right ? 600 : 400)
        var strip = Strip()
        strip.arrange([1, 2], focused: resize.id, viewport: 1012, settings: Settings(), resize: resize)
        var transition = try #require(ResizeTransition(
            resize: resize,
            strip: strip,
            now: 0,
            currentWidth: { _ in 500 }
        ))
        #expect(transition.id == (right ? 2 : 1))
        let offset = strip.leftEdge(at: right ? 1 : 0, scrollOffset: strip.scroll)
        let target = screen.frame(offset: offset, width: strip.width(of: transition.id))
        var placement = WindowPlacement(frame: transition.frame(on: screen, offset: offset))
        #expect(placement.frame.width == 500)
        for tick in 1 ... 8 {
            let time = Double(tick) / 60
            transition.advance(to: time, frameStart: time - 1.0 / 60, animated: true)
            let frame = transition.frame(on: screen, offset: offset)
            _ = placement.move(to: frame, now: time, setSize: { _ in .success }, setPosition: { _ in .success })
            #expect(placement.frame == frame)
            #expect(right ? frame.maxX == target.maxX : frame.minX == target.minX)

            if tick == 3 {
                #expect(abs(frame.width - 500) > 0 && abs(frame.width - 500) < 100)
                var reduced = transition
                reduced.advance(to: time, frameStart: time, animated: false)
                #expect(reduced.frame(on: screen, offset: offset) == target)
            }
        }
        #expect(!transition.moving)
        #expect(placement.frame == target)
    }
}

@Test func `preset animation shifts following columns without changing the gap`() throws {
    let screen = DisplayArea(
        bounds: CGRect(x: 0, y: 0, width: 1600, height: 600),
        viewport: CGRect(x: 0, y: 0, width: 1600, height: 600)
    )
    var strip = Strip()
    let settings = Settings(columnWidth: 400)
    strip.arrange([1, 2, 3], focused: 2, viewport: 1600, settings: settings)
    strip.cycleWidth(of: 2, increasing: true, settings: settings)
    strip.arrange([1, 2, 3], focused: 2, viewport: 1600, settings: settings)
    var transition = try #require(ResizeTransition(preset: 2, strip: strip, start: 400, now: 0))
    transition.advance(to: 0.05, frameStart: 0, animated: true)
    let frame = transition.frame(on: screen, offset: strip.leftEdge(at: 1, scrollOffset: 0))
    #expect(frame.width > 400 && frame.width < CGFloat(strip.width(of: 2)))
    #expect(transition.shift(at: 0) == 0)
    #expect(transition.shift(at: 1) == 0)
    #expect(strip.leftEdge(at: 2, scrollOffset: 0) + transition.shift(at: 2) == Int(frame.maxX) + settings.gap)
}

@Test func `repeated presets continue from the drawn frame with momentum`() throws {
    let area = CGRect(x: 0, y: 0, width: 1600, height: 900)
    let screen = DisplayArea(bounds: area, viewport: area)
    var strip = Strip()
    let settings = Settings()
    strip.arrange([1], focused: 1, viewport: 1600, settings: settings)
    let initialWidth = strip.width(of: 1)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    var first = try #require(ResizeTransition(preset: 1, strip: strip, start: initialWidth, now: 0))
    first.advance(to: 0.08, frameStart: 0, animated: true)
    let drawn = first.frame(on: screen, offset: 0)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    var next = try #require(ResizeTransition(
        preset: 1, strip: strip, start: Int(drawn.width), now: 0.08, previous: first
    ))
    #expect(next.frame(on: screen, offset: 0) == drawn)
    first.advance(to: 0.09, frameStart: 0.08, animated: true)
    next.advance(to: 0.09, frameStart: 0.08, animated: true)
    #expect(next.frame(on: screen, offset: 0).width >= first.frame(on: screen, offset: 0).width)
    next.advance(to: 0.3, frameStart: 0.09, animated: true)
    #expect(next.frame(on: screen, offset: 0) == area)
}

@Test func `slow preset writes keep the neighbor aligned without a final jump`() throws {
    let area = CGRect(x: 0, y: 0, width: 2548, height: 1398)
    let screen = DisplayArea(bounds: area, viewport: area, gap: 6)
    var strip = Strip()
    let settings = Settings(gap: 6)
    strip.arrange([1, 2], focused: 1, viewport: 2548, settings: settings)
    strip.cycleWidth(of: 1, increasing: true, settings: settings)
    strip.arrange([1, 2], focused: 1, viewport: 2548, settings: settings)
    var transition = try #require(ResizeTransition(preset: 1, strip: strip, start: 1271, now: 0))
    #expect(!transition.shouldPause(focused: 2, scrolling: false) { _ in true })
    #expect(!transition.shouldPause(focused: 1, scrolling: true) { _ in true })
    var previous: CGFloat = 1271
    var steps = 0
    // A busy editor accepts one resize every four 120 Hz display ticks.
    for tick in 1 ... 60 where transition.moving {
        let busy = !tick.isMultiple(of: 4)
        let paused = transition.shouldPause(focused: 1, scrolling: false) { id in id == 1 && busy }
        #expect(paused == busy)
        guard !paused else { continue }

        transition.advance(to: Double(tick) / 120, frameStart: Double(tick - 1) / 120, animated: true)
        let frame = transition.frame(on: screen, offset: 0)
        let neighbor = strip.leftEdge(at: 1, scrollOffset: 0) + transition.shift(at: 1)
        #expect(neighbor == Int(frame.maxX) + 6)
        #expect(frame.width > previous && frame.width - previous < 65)
        previous = frame.width
        steps += 1
    }
    #expect(steps >= 10)
    #expect(!transition.moving)
    #expect(previous == CGFloat(strip.width(of: 1)))
}

@Test func `preset resize and viewport scroll share a synchronized duration`() throws {
    let settings = Settings()
    var strip = Strip()
    strip.arrange([1, 2], focused: 2, viewport: 1012, settings: settings)
    strip.cycleWidth(of: 2, increasing: true, settings: settings)
    strip.arrange([1, 2], focused: 2, viewport: 1012, settings: settings)
    let duration = Slide.duration(for: max(abs(strip.scroll), abs(strip.width(of: 2) - 500)))
    var slide = Slide(at: 0)
    slide.aim(at: strip.scroll, now: 0, animated: true, duration: duration)
    var transition = try #require(ResizeTransition(
        preset: 2, strip: strip, start: 500, now: 0, duration: duration
    ))
    let area = CGRect(x: 0, y: 0, width: 1012, height: 600)
    let screen = DisplayArea(bounds: area, viewport: area)
    for tick in 1 ... 12 {
        let time = duration * Double(tick) / 12
        let start = duration * Double(tick - 1) / 12
        slide.advance(to: time, frameStart: start)
        transition.advance(to: time, frameStart: start, animated: true)
        let left = strip.leftEdge(at: 1, scrollOffset: slide.position)
        let frame = transition.frame(on: screen, offset: left)
        #expect(frame.maxX == area.maxX)
        if tick == 6 { #expect(slide.moving && transition.moving) }
    }
    #expect(!slide.moving && !transition.moving)
}

@Test func `a lone window stays centered through both directions of a preset wrap`() throws {
    let area = CGRect(x: 12, y: 30, width: 1012, height: 600)
    let screen = DisplayArea(bounds: area, viewport: area)
    let settings = Settings()
    var strip = Strip()
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    for increasing in [true, true, true, false] {
        let start = strip.width(of: 1)
        strip.cycleWidth(of: 1, increasing: increasing, settings: settings)
        strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
        var transition = try #require(ResizeTransition(preset: 1, strip: strip, start: start, now: 0))
        let left = strip.leftEdge(at: 0, scrollOffset: strip.scroll)
        for tick in 0 ... 12 {
            let time = Double(tick) / 60
            transition.advance(to: time, frameStart: time - 1.0 / 60, animated: true)
            let frame = transition.frame(on: screen, offset: left)
            try #require(abs(frame.midX - area.midX) <= 0.5)
        }
        #expect(transition.frame(on: screen, offset: left).minX == area.minX + CGFloat(left))
    }
}

@Test func `opening and closing a second window smoothly glides the first between center and left`() throws {
    let settings = Settings()
    var strip = Strip()
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    let centered = [UInt32(1): strip.leftEdge(at: 0, scrollOffset: 0)]
    strip.arrange([1, 2], focused: 2, viewport: 1012, settings: settings)
    var split = try #require(ColumnShifts(strip: strip, previousOffsets: centered, now: 0))
    #expect(strip.leftEdge(at: 0, scrollOffset: 0) + split.offset(for: 1) == 256)
    #expect(split.offset(for: 2) == 0)
    split.advance(to: split.duration / 2, frameStart: 0, animated: true)
    #expect((1 ..< 256).contains(split.offset(for: 1)))
    split.advance(to: split.duration, frameStart: split.duration / 2, animated: true)
    #expect(!split.moving)
    #expect(split.offset(for: 1) == 0)

    let left = [UInt32(1): strip.leftEdge(at: 0, scrollOffset: 0)]
    strip.arrange([1], focused: 1, viewport: 1012, settings: settings)
    var recenter = try #require(ColumnShifts(strip: strip, previousOffsets: left, now: 0))
    #expect(strip.leftEdge(at: 0, scrollOffset: 0) + recenter.offset(for: 1) == 0)
    recenter.advance(to: recenter.duration / 2, frameStart: 0, animated: false)
    #expect(!recenter.moving)
    #expect(recenter.offset(for: 1) == 0)
}

@Test func `inserting or closing a middle window smoothly parts and closes following columns`() throws {
    let settings = Settings()
    var strip = Strip()
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings)
    let beforeInsert = Dictionary(uniqueKeysWithValues: strip.order.enumerated().map {
        ($0.element, strip.leftEdge(at: $0.offset, scrollOffset: 0))
    })
    strip.arrange([3, 1, 2], focused: 3, viewport: 1012, settings: settings)
    var parted = try #require(ColumnShifts(strip: strip, previousOffsets: beforeInsert, now: 0))
    #expect(parted.offset(for: 1) == 0)
    #expect(parted.offset(for: 3) == 0)
    #expect(strip.leftEdge(at: 2, scrollOffset: 0) + parted.offset(for: 2) == 512)
    parted.advance(to: parted.duration, frameStart: 0, animated: true)
    #expect(!parted.moving)
    #expect(strip.leftEdge(at: 2, scrollOffset: 0) + parted.offset(for: 2) == 1024)

    let beforeClose = Dictionary(uniqueKeysWithValues: strip.order.enumerated().map {
        ($0.element, strip.leftEdge(at: $0.offset, scrollOffset: 0))
    })
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings)
    var closed = try #require(ColumnShifts(strip: strip, previousOffsets: beforeClose, now: 0))
    #expect(closed.offset(for: 1) == 0)
    #expect(strip.leftEdge(at: 1, scrollOffset: 0) + closed.offset(for: 2) == 1024)
    closed.advance(to: closed.duration, frameStart: 0, animated: true)
    #expect(!closed.moving)
    #expect(strip.leftEdge(at: 1, scrollOffset: 0) + closed.offset(for: 2) == 512)
}
