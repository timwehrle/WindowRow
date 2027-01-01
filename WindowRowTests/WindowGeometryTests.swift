import AppKit
import os
import Testing
@testable import WindowRow

@Test func `a divider stops at the adjacent app minimum`() {
    var strip = Strip()
    let settings = Settings(gap: 12)
    strip.arrange([1, 2], focused: 1, viewport: 1012, settings: settings)
    strip.arrange(
        [1, 2], focused: 1, viewport: 1012, settings: settings,
        resize: .init(id: 1, edge: .right, width: 700),
        constrainedWidth: { id, width in id == 2 && width < 400 ? 400 : nil }
    )
    #expect(strip.width(of: 1) == 600)
    #expect(strip.width(of: 2) == 400)
}

@Test func `full width aligns both edges of a fractional display`() {
    let area = CGRect(x: -1000.4, y: 30.5, width: 999.2, height: 680.4).alignedToPoints
    let screen = DisplayArea(bounds: area, viewport: area)
    let frame = screen.frame(offset: 0, width: Int(area.width))
    #expect(frame.minX == -1000)
    #expect(frame.maxX == -1)
    #expect(frame.minY == 31)
    #expect(frame.maxY == 711)
}

@Test func `a parked column on the middle screen leaves the viewport clear`() {
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let area = bounds.insetBy(dx: 12, dy: 12)
    let neighbors = [bounds.offsetBy(dx: -1200, dy: 0), bounds.offsetBy(dx: 1200, dy: 0)]
    let screen = DisplayArea(bounds: bounds, viewport: area, gap: 12, neighbors: neighbors)
    let parked = screen.frame(offset: 1188, width: 582)
    #expect(parked.intersects(bounds))
    #expect(!parked.intersects(area))
    #expect(!neighbors.contains { $0.intersects(parked) })
    #expect(parked.midX > bounds.midX)
}

@Test func `an immediate width readback corrects the adjacent offset before another scan`() {
    let settings = Settings(gap: 12)
    var strip = Strip()
    strip.arrange([1, 2], focused: 1, viewport: 1200, settings: settings)
    strip.toggleFullWidth(of: 1)
    strip.arrange([1, 2], focused: 1, viewport: 1200, settings: settings)
    for start in [600, 900] {
        var placement = WindowPlacement(frame: CGRect(x: 0, y: 0, width: start, height: 700))
        let target = CGRect(x: 0, y: 0, width: 1200, height: 700)
        _ = placement.move(to: target, now: 0, setSize: { _ in .success }, setPosition: { _ in .success })
        placement.readBackSize(CGSize(width: 900, height: 699), final: true)
        var row = strip
        let changed = row.reconcileWidths { id, width in
            id == 1 ? placement.layoutWidth(for: width, height: 700) : nil
        }
        #expect(changed)
        #expect(row.leftEdge(at: 1, scrollOffset: 0) == 912)
        #expect(row.requestedWidth(of: 1) == 1200)
        #expect(placement.constrainedWidth(for: 1100) == nil)
        placement.observe(target)
        #expect(placement.layoutWidth(for: 1200, height: 700) == nil)
    }
}

@Test func `tiny windows retain identity without entering the AX scan`() {
    let inventory = WindowInventory([[
        kCGWindowOwnerPID as String: pid_t(12345),
        kCGWindowNumber as String: CGWindowID(2),
        kCGWindowIsOnscreen as String: true,
        kCGWindowAlpha as String: 1.0,
        kCGWindowLayer as String: 0,
        kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 49, height: 500).dictionaryRepresentation
    ]])
    #expect(inventory.existing.contains(2))
    #expect(inventory.processes.isEmpty)
    #expect(inventory.bounds.isEmpty)
}

@Test func `a queued writer receives a wakeup even when completion races submission`() async throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    let placements: [CGWindowID: WindowPlacement] = [1: .init(frame: frame)]
    let move = FrameMove(id: 1, pid: 44, frame: frame) { _, _ in .success }
    var scheduler = FrameScheduler()
    let woke = OSAllocatedUnfairLock(initialState: false)
    scheduler.enqueue(move)
    scheduler.submit(placements: placements)
    scheduler.enqueue(move)
    scheduler.submit(placements: placements) { woke.withLock { $0 = true } }
    let deadline = ContinuousClock.now + .seconds(1)
    while !woke.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(woke.withLock { $0 })
    #expect(scheduler.collect().first?.first?.id == 1)
    #expect(scheduler.busy)
}

@Test func `a clamped animation keeps columns together and permits an immediate reversal`() throws {
    let settings = Settings(gap: 12)
    var strip = Strip()
    strip.arrange([1, 2], focused: 1, viewport: 1200, settings: settings)
    strip.toggleFullWidth(of: 1)
    strip.arrange([1, 2], focused: 1, viewport: 1200, settings: settings)
    var transition = try #require(ResizeTransition(preset: 1, strip: strip, start: 600, now: 0))
    let start = CGRect(x: 0, y: 0, width: 600, height: 700)
    var placement = WindowPlacement(frame: start)
    let target = CGRect(x: 0, y: 0, width: 1000, height: 700)
    _ = placement.move(to: target, now: 0, setSize: { _ in .success }, setPosition: { _ in .success })
    placement.readBackSize(CGSize(width: 900, height: 700), final: false)
    transition.advance(to: 1, frameStart: 0, animated: false)
    let shift = transition.shift(at: 1, spacingWidth: placement.spacingWidth)
    #expect(strip.leftEdge(at: 1, scrollOffset: 0) + shift == 912)
    #expect(placement.spacingWidth(for: 850) == 850)
    #expect(placement.constrainedWidth(for: 1200) == nil)
}

@Test func `a click clears on release while a real drag retains only its final scan data`() throws {
    var drag = Drag(id: 1, initial: CGRect(x: 0, y: 0, width: 500, height: 600), started: 1)
    #expect(drag.released == nil)
    drag.didDrag = true
    let released = try #require(drag.released)
    #expect(!released.held)
    #expect(released.resize(to: CGRect(x: 0, y: 0, width: 700, height: 600))?.width == 700)
}

@Test func `the landing frame corrects an acknowledged but missed position before a scan`() {
    var placement = WindowPlacement(frame: CGRect(x: 1400, y: 30, width: 1271, height: 900))
    let previous = CGPoint(x: 1295, y: 30)
    let target = CGPoint(x: 1283, y: 30)
    var writes: [CGPoint] = []
    var reads = 0

    for point in [previous, target] {
        let result = placement.movePosition(
            to: point, verify: point == target,
            setPosition: { point in
                writes.append(point)
                return .success
            },
            readPosition: {
                reads += 1
                return previous
            }
        )
        #expect(result == .success)
    }
    #expect(reads == 1)
    #expect(writes == [previous, target, target])
    #expect(placement.frame.origin == target)
}

@Test func `failed landing correction preserves the observed position for recovery`() {
    let previous = CGPoint(x: 1305, y: 30)
    var placement = WindowPlacement(frame: CGRect(origin: previous, size: CGSize(width: 1271, height: 900)))
    var writes = 0
    let result = placement.movePosition(
        to: CGPoint(x: 1283, y: 30), verify: true,
        setPosition: { _ in
            writes += 1
            return writes == 1 ? .success : .cannotComplete
        },
        readPosition: { previous }
    )
    #expect(writes == 2)
    #expect(result == .cannotComplete)
    #expect(placement.frame.origin == previous)
}

@Test func `an aligned window needs only one final position write`() {
    var placement = WindowPlacement(frame: CGRect(x: 1295, y: 30, width: 1271, height: 900))
    let target = CGPoint(x: 1283, y: 30)
    var writes: [CGPoint] = []
    let result = placement.movePosition(
        to: target, verify: true,
        setPosition: { point in
            writes.append(point)
            return .success
        },
        readPosition: { target }
    )
    #expect(result == .success)
    #expect(writes == [target])
    #expect(placement.frame.origin == target)
}

@Test func `default percentage columns share gaps and follow the viewport`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .preset(33))
    strip.arrange([1, 2, 3], focused: 1, viewport: 1188, settings: settings)
    #expect(strip.width(of: 1) == 388)
    #expect(strip.leftEdge(at: 2, scrollOffset: strip.scroll) == 800)
    strip.arrange([1, 2, 3], focused: 1, viewport: 1488, settings: settings)
    #expect(strip.width(of: 3) == 488)
    #expect(strip.leftEdge(at: 2, scrollOffset: strip.scroll) == 1000)
}

@Test func `growing taller while moving up makes vertical room before resizing`() {
    var actual = CGRect(x: 200, y: 300, width: 600, height: 400)
    var placement = WindowPlacement(frame: actual)
    let tall = CGRect(x: 700, y: 40, width: 700, height: 900)
    _ = placement.move(
        to: tall, now: 0,
        setSize: { size in
            actual.size.width = size.width
            actual.size.height = min(size.height, 980 - actual.minY)
            return .success
        },
        setPosition: {
            actual.origin = $0
            return .success
        }
    )
    #expect(actual == tall)
}

@Test func `a size clamped before moving right or across displays is reapplied after moving`() {
    var actual = CGRect(x: 100, y: 40, width: 500, height: 500)
    var placement = WindowPlacement(frame: actual)
    let destination = CGRect(x: 1500, y: 40, width: 1200, height: 900)
    var sizeWrites = 0
    let result = placement.move(
        to: destination, now: 0,
        setSize: { size in
            sizeWrites += 1
            // Simulate a smaller source display clamping width before the move.
            let maxWidth: CGFloat = actual.minX < 1440 ? 900 : 1440
            actual.size.width = min(size.width, maxWidth)
            actual.size.height = size.height
            return .success
        },
        setPosition: {
            actual.origin = $0
            return .success
        },
        readSize: { actual.size }
    )
    #expect(result == .success)
    #expect(sizeWrites == 2)
    #expect(actual == destination)
}

@Test func `initial size check only fires until the target size has been attempted`() {
    var placement = WindowPlacement(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
    let desired = CGSize(width: 800, height: 900)
    #expect(placement.needsInitialSize(for: desired, current: placement.frame.size))
    _ = placement.move(
        to: CGRect(origin: .zero, size: desired), now: 0,
        setSize: { _ in .success }, setPosition: { _ in .success }
    )
    placement.observe(CGRect(x: 0, y: 0, width: 798, height: 896))
    #expect(!placement.needsInitialSize(for: desired, current: placement.frame.size))
}
