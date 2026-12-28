import ApplicationServices
import Foundation
import os
import Testing

private let initial = CGRect(x: 0, y: 0, width: 800, height: 600)
private let target = CGRect(x: 50, y: 10, width: 500, height: 700)

@Test func `failed position keeps the old origin and the successful resize`() {
    var placement = WindowPlacement(frame: initial)
    let result = placement.move(
        to: target, now: 0, setSize: { _ in .success }, setPosition: { _ in .cannotComplete }
    )
    #expect(result == .cannotComplete)
    #expect(placement.frame == CGRect(origin: initial.origin, size: target.size))

    placement.observe(placement.frame)
    let retry = placement.move(
        to: target, now: 1,
        setSize: { _ in
            Issue.record("Already resized")
            return .failure
        },
        setPosition: { _ in .success }
    )
    #expect(retry == .success)
    #expect(placement.frame == target)
}

@Test func `rejected resize still allows scrolling without a resize on every frame`() {
    var placement = WindowPlacement(frame: initial)
    var attempts = 0
    for step in 0 ..< 3 {
        let next = target.offsetBy(dx: CGFloat(step), dy: 0)
        _ = placement.move(
            to: next, now: Double(step) / 60,
            setSize: { _ in
                attempts += 1
                return .failure
            },
            setPosition: { _ in .success }
        )
        #expect(placement.frame == CGRect(origin: next.origin, size: initial.size))
    }
    #expect(attempts == 1)
}

@Test func `focus border follows the actual maximum width through scrolling and retries`() {
    let wide = CGRect(x: 50, y: 10, width: 1200, height: 700)
    let capped = CGRect(x: 50, y: 10, width: 900, height: 700)
    var placement = WindowPlacement(frame: capped)
    var reads = 0
    for time in [0.0, 1.0, 2.0, 12.0] {
        _ = placement.move(
            to: wide, now: time, setSize: { _ in .success }, setPosition: { _ in .success }
        )
        placement.confirmResize {
            reads += 1
            return capped
        }
        #expect(placement.frame == capped)

        placement.recordPosition(CGPoint(x: -100, y: 10))
        #expect(placement.frame == capped.offsetBy(dx: -150, dy: 0))
        placement.observe(placement.frame)
    }
    #expect(reads == 3)
}

@Test func `clamped sizes back off and retry after a delay or a layout change`() {
    var placement = WindowPlacement(frame: initial)
    var sizes: [CGSize] = []
    let clamped = CGRect(origin: target.origin, size: initial.size)
    func scan(_ frame: CGRect, now: Double) {
        placement.observe(clamped)
        _ = placement.move(
            to: frame, now: now,
            setSize: { size in
                sizes.append(size)
                return .success
            },
            setPosition: { _ in .success }
        )
    }

    scan(target, now: 0)
    scan(target, now: 1)
    scan(target, now: 2)
    #expect(sizes == [target.size, target.size])
    #expect(placement.frame == clamped)
    scan(target, now: 12)
    #expect(sizes.count == 3)
    let larger = target.insetBy(dx: -50, dy: 0)
    scan(larger, now: 13)
    #expect(sizes.last == larger.size)
}

@Test func `timeout stops further writes to the app until a later scan`() {
    var placement = WindowPlacement(frame: initial)
    let result = placement.move(
        to: target, now: 0,
        setSize: { _ in .cannotComplete },
        setPosition: { _ in
            Issue.record("Position attempted after a timeout")
            return .success
        }
    )
    #expect(result == .cannotComplete)
    #expect(placement.frame == initial)

    var recovery = WindowRecovery()
    recovery.timedOut(42, now: 0)
    #expect(!recovery.canScan(42, now: 0.5))
    recovery.finishScan(startedAt: 0.5)
    #expect(recovery.isWaiting(42))
    #expect(!recovery.isWaiting(43))
    #expect(recovery.canScan(42, now: 1))
    #expect(recovery.isWaiting(42))
    recovery.finishScan(startedAt: 1)
    #expect(!recovery.isWaiting(42))
}

@Test func `failed scan preserves visible slots and cycling skips the unavailable app`() {
    let retained = WindowRecovery.retainedWindows(
        in: [1, 2, 3, 4, 5], for: 42,
        previous: [1: 41, 2: 42, 3: 43, 4: 42, 5: 42, 6: 42],
        visible: [1: 41, 2: 42, 3: 43, 5: 44, 6: 42]
    )
    #expect(retained == [2])
    var strip = Strip()
    strip.arrange([1, 2, 3, 4, 5], focused: 1, viewport: 1012, settings: Settings())
    strip.arrange([3, 1] + retained, focused: 1, viewport: 1012, settings: Settings())
    #expect(strip.neighbor(of: 1, steps: 1) { !retained.contains($0) } == 3)
    #expect(strip.neighbor(of: 2, steps: 1) { !retained.contains($0) } == 3)
    #expect(strip.neighbor(of: 2, steps: -1) { !retained.contains($0) } == 1)
    #expect(strip.neighbor(of: 2, steps: 1) { _ in false } == nil)
    strip.arrange([3, 1, 2], focused: 1, viewport: 1012, settings: Settings())
    #expect(strip.order == [1, 2, 3])
}

@Test func `native resize follows the moving edge and can return to its starting width`() throws {
    let drag = Drag(id: 7, initial: initial, started: 0)
    #expect(drag.resize(to: initial.offsetBy(dx: 30, dy: 0)) == nil)
    #expect(drag.resize(to: initial.insetBy(dx: 0, dy: 20)) == nil)

    let left = try #require(drag.resize(to: CGRect(x: 100, y: 0, width: 700, height: 600)))
    #expect(left.edge == .left)
    #expect(left.width == 700)
    let reset = try #require(drag.resize(to: initial, continuing: left.edge))
    #expect(reset.edge == .left)
    #expect(reset.width == 800)
    let right = try #require(drag.resize(to: CGRect(x: 0, y: 0, width: 900, height: 600)))
    #expect(right.edge == .right)
    #expect(right.width == 900)
}

@Test func `frame writes preserve app order and isolate timeouts`() {
    let calls = OSAllocatedUnfairLock(initialState: [pid_t: [Int]]())
    func move(_ id: CGWindowID, pid: pid_t, result: AXError) -> FrameMove {
        FrameMove(id: id, pid: pid, point: CGPoint(x: Int(id), y: 0)) { point in
            calls.withLock { $0[pid, default: []].append(Int(point.x)) }
            return result
        }
    }

    let results = FrameMove.perform([
        move(1, pid: 40, result: .cannotComplete),
        move(2, pid: 41, result: .success),
        move(3, pid: 40, result: .success),
        move(4, pid: 41, result: .failure),
        move(5, pid: 41, result: .success)
    ])
    let order = calls.withLock { $0 }
    #expect(order == [40: [1], 41: [2, 4, 5]])
    #expect(results == [1: .cannotComplete, 2: .success, 4: .failure, 5: .success])
}

@Test func `a missed animation frame retries on the settling scan before a full timeout`() {
    var recovery = WindowRecovery()
    recovery.deferUntilScan(42, now: 1)
    #expect(recovery.isWaiting(42))
    #expect(recovery.canScan(42, now: 1.02))
    recovery.finishScan(startedAt: 1.02)
    #expect(!recovery.isWaiting(42))

    recovery.timedOut(42, now: 1.03)
    recovery.deferUntilScan(42, now: 1.04)
    recovery.finishScan(startedAt: 1.02)
    #expect(!recovery.canScan(42, now: 1.25))
    #expect(recovery.isWaiting(42))
}

@Test func `a busy app can catch up during a slide but repeated stalls wait for a scan`() {
    var recovery = WindowRecovery()
    recovery.missedFrame(42, now: 1)
    #expect(!recovery.canMove(42, now: 1.008))
    #expect(recovery.canMove(43, now: 1.008))
    #expect(recovery.canMove(42, now: 1.02))
    recovery.moved(42)
    recovery.missedFrame(42, now: 1.04)
    #expect(recovery.canMove(42, now: 1.06))
    recovery.missedFrame(42, now: 1.06)
    #expect(!recovery.canMove(42, now: 1.1))
    recovery.finishScan(startedAt: 1.1)
    #expect(recovery.canMove(42, now: 1.1))
}

@Test func `Space motion during a click cannot reorder columns`() {
    var drag = Drag(id: 7, initial: initial, started: 0)
    let shifted = initial.offsetBy(dx: 800, dy: 0)
    #expect(!drag.moved(to: shifted, continuing: false))
    drag.didDrag = true
    #expect(drag.moved(to: shifted, continuing: false))
    #expect(drag.moved(to: initial, continuing: true))
}

@Test func `offscreen windows keep their saved positions without a Space membership result`() {
    let inventory = WindowInventory([[
        kCGWindowOwnerPID as String: pid_t(12345),
        kCGWindowNumber as String: CGWindowID(2),
        kCGWindowIsOnscreen as String: false
    ]])
    #expect(inventory.existing.contains(2))
    #expect(inventory.processes.isEmpty)
    #expect(inventory.bounds.isEmpty)
    var strip = Strip()
    strip.arrange([1, 2, 3], focused: 1, viewport: 800, settings: Settings())
    strip.arrange(
        [3, 1], focused: 1, viewport: 800, settings: Settings(),
        retainMissing: inventory.existing.contains
    )
    #expect(strip.order == [1, 3])
    strip.arrange([2, 3, 1], focused: 1, viewport: 800, settings: Settings())
    #expect(strip.order == [1, 2, 3])
}
