import ApplicationServices
import Foundation
import os
import Testing
@testable import WindowRow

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

@Test func `rejected resize suppresses repeats of the same size while allowing scrolling and new widths`() {
    var placement = WindowPlacement(frame: initial)
    var requests: [CGFloat] = []
    for step in 0 ..< 3 {
        let next = CGRect(x: CGFloat(step), y: 0, width: 880, height: 600)
        _ = placement.move(
            to: next, now: Double(step) / 60,
            setSize: { size in
                requests.append(size.width)
                return .failure
            },
            setPosition: { _ in .success }
        )
        #expect(placement.frame == CGRect(origin: next.origin, size: initial.size))
    }
    for width: CGFloat in [700, 1100] {
        let next = CGRect(x: 2, y: 0, width: width, height: 600)
        _ = placement.move(
            to: next, now: 0.1,
            setSize: { size in
                requests.append(size.width)
                return .success
            },
            setPosition: { _ in .success }
        )
    }
    #expect(requests == [880, 700, 1100])
    #expect(placement.frame.width == 1100)
}

@Test func `focus border follows the actual maximum width through scrolling without periodic probes`() {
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
    #expect(reads == 2)
}

@Test func `clamped sizes stay stable until a layout change`() {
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
    #expect(sizes.count == 2)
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

@Test func `native resize leaves neighbors alone until release and follows the released edge`() throws {
    var drag = Drag(id: 7, initial: initial, started: 0, didDrag: true)
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(800))
    let ids: [CGWindowID] = [7, 8, 9]
    strip.arrange(ids, focused: 7, viewport: 1612, settings: settings)

    for width: CGFloat in [840, 950] {
        let frame = CGRect(x: 0, y: 0, width: width, height: 600)
        #expect(!drag.moved(to: frame, continuing: false))
        #expect(drag.resize(to: frame) == nil)
    }

    drag.held = false
    #expect(drag.resize(to: initial) == nil)
    #expect(drag.resize(to: initial.offsetBy(dx: 30, dy: 0)) == nil)
    #expect(drag.resize(to: initial.insetBy(dx: 0, dy: 20)) == nil)

    let left = try #require(drag.resize(to: CGRect(x: 100, y: 0, width: 700, height: 600)))
    #expect(left.edge == .left)
    #expect(left.width == 700)

    let final = CGRect(x: 0, y: 0, width: 900, height: 600)
    let right = try #require(drag.resize(to: final))
    #expect(right.edge == .right)
    strip.arrange(ids, focused: 7, viewport: 1612, settings: settings, resize: right)
    #expect(ids.map(strip.width) == [900, 700, 800])
}

@Test func `frame writes preserve app order and isolate timeouts`() async throws {
    let calls = OSAllocatedUnfairLock(initialState: [pid_t: [Int]]())
    func move(_ id: CGWindowID, pid: pid_t, result: AXError) -> FrameMove {
        FrameMove(id: id, pid: pid, frame: target) { _, _ in
            calls.withLock { $0[pid, default: []].append(Int(id)) }
            return result
        }
    }

    let results = try await performMoves([
        move(1, pid: 40, result: .cannotComplete),
        move(2, pid: 41, result: .success),
        move(3, pid: 40, result: .success),
        move(4, pid: 41, result: .failure),
        move(5, pid: 41, result: .success)
    ])
    let order = calls.withLock { $0 }
    #expect(order == [40: [1], 41: [2, 4, 5]])
    #expect(results.mapValues(\.error) == [1: .cannotComplete, 2: .success, 4: .failure, 5: .success])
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

@Test func `Space motion during a click cannot reorder columns`() {
    var drag = Drag(id: 7, initial: initial, started: 0)
    let shifted = initial.offsetBy(dx: 800, dy: 0)
    #expect(!drag.moved(to: shifted, continuing: false))
    drag.didDrag = true
    #expect(drag.moved(to: shifted, continuing: false))
    #expect(drag.moved(to: initial, continuing: true))
}

@Test func `offscreen windows are tracked as existing without bounds`() {
    let inventory = WindowInventory([[
        kCGWindowOwnerPID as String: pid_t(12345),
        kCGWindowNumber as String: CGWindowID(2),
        kCGWindowIsOnscreen as String: false
    ]])
    #expect(inventory.existing.contains(2))
    #expect(inventory.processes.isEmpty)
    #expect(inventory.bounds.isEmpty)
}

@Test func `growing to full width makes room before requesting the larger size`() {
    var actual = CGRect(x: 65, y: 6, width: 2489, height: 1398)
    var placement = WindowPlacement(frame: actual)
    let full = CGRect(x: 6, y: 6, width: 2548, height: 1398)
    _ = placement.move(
        to: full, now: 0,
        setSize: { size in
            actual.size.width = min(size.width, 2560 - actual.minX)
            return .success
        },
        setPosition: {
            actual.origin = $0
            return .success
        }
    )
    #expect(actual == full)
}

@Test func `a delayed resize readback cannot block the next shortcut before a scan`() {
    var placement = WindowPlacement(frame: initial)
    var sizes: [CGSize] = []
    for width: CGFloat in [1000, 1500, 500] {
        let next = CGRect(x: 0, y: 0, width: width, height: 600)
        _ = placement.move(
            to: next, now: 0,
            setSize: {
                sizes.append($0)
                return .success
            },
            setPosition: { _ in .success }
        )
        placement.confirmResize { initial }
    }
    #expect(sizes.map(\.width) == [1000, 1500, 500])
}

@Test func `a slow app does not block a second move in another app`() async throws {
    let secondMove = DispatchSemaphore(value: 0)
    let results = try await performMoves([
        FrameMove(id: 1, pid: 40, frame: target) { placement, target in
            placement.move(
                to: target, now: 0,
                setSize: { _ in secondMove.wait(timeout: .now() + 1) == .success ? .success : .cannotComplete },
                setPosition: { _ in .success }
            )
        },
        FrameMove(id: 2, pid: 41, frame: target) { _, _ in .success },
        FrameMove(id: 3, pid: 41, frame: target) { _, _ in
            secondMove.signal()
            return .success
        }
    ])
    #expect(results[1]?.error == .success)
    #expect(results[1]?.placement.frame == target)
}

private func performMoves(_ moves: [FrameMove]) async throws -> [CGWindowID: FrameMove.Result] {
    var scheduler = FrameScheduler()
    var placements: [CGWindowID: WindowPlacement] = [:]
    for move in moves {
        scheduler.enqueue(move)
        placements[move.id] = WindowPlacement(frame: initial)
    }
    scheduler.submit(placements: placements)
    var results: [FrameMove.Result] = []
    while scheduler.busy {
        results += try await scheduler.waitForResults()
    }
    return Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
}

extension FrameScheduler {
    mutating func waitForResults() async throws -> [FrameMove.Result] {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let results = collect().flatMap(\.self)

            if !results.isEmpty { return results }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw CancellationError()
    }
}

@Test func `a blocked app keeps only the newest frame while another app continues`() async throws {
    var scheduler = FrameScheduler()
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var placements: [CGWindowID: WindowPlacement] = [1: .init(frame: initial), 2: .init(frame: initial)]
    scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: target) { placement, frame in
        guard release.wait(timeout: .now() + 5) == .success else { return .cannotComplete }

        placement.recordPosition(frame.origin)
        return .success
    })
    scheduler.submit(placements: placements)
    for tick in 1 ... 100 {
        let frame = initial.offsetBy(dx: CGFloat(tick), dy: 0)
        scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: frame) { placement, frame in
            #expect(placement.frame.origin == target.origin)
            placement.recordPosition(frame.origin)
            return .success
        })
        scheduler.enqueue(FrameMove(id: 2, pid: 41, frame: frame) { placement, frame in
            placement.recordPosition(frame.origin)
            return .success
        })
        scheduler.submit(placements: placements)
        let results = try await scheduler.waitForResults()
        #expect(results.map(\.id) == [2])
        #expect(results.first?.placement.frame == frame)
        placements[2] = results.first?.placement
    }
    release.signal()
    let first = try await scheduler.waitForResults()
    #expect(first.map(\.id) == [1])
    placements[1] = first.first?.placement
    scheduler.submit(placements: placements)
    let final = try await scheduler.waitForResults()
    #expect(final.map(\.id) == [1])
    #expect(final.first?.placement.frame == initial.offsetBy(dx: 100, dy: 0))
    #expect(!scheduler.busy)
}

@Test func `two different requests confirm a width bound until an actual resize disproves it`() {
    for widths in [[1000, 1200, 1600], [600, 400, 200]] {
        var placement = WindowPlacement(frame: initial)
        var requests: [Int] = []
        func request(_ width: Int, at time: Double) {
            var frame = initial
            frame.size.width = CGFloat(width)
            _ = placement.move(
                to: frame, now: time, setSize: { size in
                    requests.append(Int(size.width))
                    return .success
                }, setPosition: { _ in .success }
            )
            placement.observe(initial)
        }

        for width in widths.prefix(2) {
            request(width, at: 0)
            request(width, at: 1)
        }
        #expect(placement.constrainedWidth(for: widths[2]) == 800)
        request(widths[2], at: 2)
        #expect(requests == [widths[0], widths[0], widths[1], widths[1]])
        request(widths[2], at: 12)
        #expect(requests.count == 4)
        var relaxed = initial
        relaxed.size.width = CGFloat(widths[2])
        placement.observe(relaxed)
        #expect(placement.constrainedWidth(for: widths[2]) == nil)
    }
}

@Test func `terminal rounding stays local to a single preset and invalidates on viewport changes`() {
    var placement = WindowPlacement(frame: initial)
    var rounded = initial
    rounded.size.width = 805
    for tick in 0 ..< 2 {
        _ = placement.move(to: rounded, now: Double(tick), setSize: { _ in .success }, setPosition: { _ in .success })
        placement.observe(initial)
    }
    #expect(placement.constrainedWidth(for: 805) == 800)
    #expect(placement.constrainedWidth(for: 1000) == nil)
    #expect(placement.constrainedWidth(for: 805, height: initial.height - 40) == nil)
}

@Test func `a desktop change cancels queued moves and the rest of an active batch`() async throws {
    let entered = OSAllocatedUnfairLock(initialState: false)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var scheduler = FrameScheduler()
    let placements: [CGWindowID: WindowPlacement] = [1: .init(frame: initial), 2: .init(frame: initial)]
    scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: target) { _, _ in
        entered.withLock { $0 = true }
        return release.wait(timeout: .now() + 2) == .success ? .success : .cannotComplete
    })
    let stale = FrameMove(id: 2, pid: 40, frame: target) { _, _ in .success }
    scheduler.enqueue(stale)
    scheduler.submit(placements: placements)
    let deadline = ContinuousClock.now + .seconds(1)
    while !entered.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(entered.withLock { $0 })
    scheduler.enqueue(stale)
    scheduler.discardPending()
    release.signal()
    let results = try await scheduler.waitForResults()
    #expect(results.map(\.id) == [1])
    #expect(results.first?.error == .success)
    #expect(!scheduler.busy)
}

@Test func `closed windows and timed out apps leave no stale frame to replay`() async throws {
    var scheduler = FrameScheduler()
    let placements: [CGWindowID: WindowPlacement] = [1: .init(frame: initial)]
    let move = FrameMove(id: 1, pid: 40, frame: target) { _, _ in .cannotComplete }
    scheduler.enqueue(move)
    scheduler.enqueue(FrameMove(id: 2, pid: 41, frame: target) { _, _ in .success })
    scheduler.submit(placements: placements)
    scheduler.enqueue(move)
    let results = try await scheduler.waitForResults()
    #expect(results.map(\.id) == [1])
    #expect(results.first?.error == .cannotComplete)
    #expect(!scheduler.busy)
}

@Test func `one slow resize can resume during the animation and repeated timeouts stop writes`() {
    var renderer = WindowRenderer()
    let missed = FrameMove.Result(id: 1, pid: 40, placement: .init(frame: initial), error: .cannotComplete)
    renderer.apply([missed], now: 0)
    let early = renderer.recovery.takeFrameRetry(now: 0.008)
    #expect(!early)
    #expect(renderer.recovery.hasFrameRetry)
    #expect(!renderer.recovery.canMove(40, now: 0.008))
    #expect(renderer.recovery.canMove(41, now: 0.008))
    #expect(renderer.recovery.canMove(40, now: 0.020))
    let due = renderer.recovery.takeFrameRetry(now: 0.020)
    #expect(due)
    #expect(!renderer.recovery.hasFrameRetry)
    let duplicate = renderer.recovery.takeFrameRetry(now: 0.025)
    #expect(!duplicate)
    renderer.apply([.init(id: 1, pid: 40, placement: .init(frame: target), error: .success)], now: 0.03)
    #expect(renderer.placements[1]?.frame == target)
    renderer.apply([missed], now: 0.06)
    #expect(renderer.recovery.canMove(40, now: 0.08))
    renderer.apply([missed], now: 0.10)
    #expect(renderer.recovery.isWaiting(40))
    #expect(!renderer.recovery.hasFrameRetry)
    let deferred = renderer.recovery.takeFrameRetry(now: 0.15)
    #expect(!deferred)
}

@Test func `focus timeouts preserve the previous window but confirmed loss clears it`() {
    var sample = FocusSample.observed(7)
    sample.read { () throws(AXTimeout) in throw AXTimeout() }
    #expect(sample.window() == nil)
    #expect(sample.window(fallback: 42) == 42)
    sample.read { nil }
    #expect(sample.window(fallback: 42) == nil)
    sample.read { 7 }
    #expect(sample.window(fallback: 42) == 7)
}

@Test func `missing AX windows and focus recover even when visible bounds stay unchanged`() {
    var scan = Desktop.Scan()
    let visible: [CGWindowID: pid_t] = [42: 123, 43: 456]
    func needsRecheck() -> Bool {
        scan.needsRecheck(frontmost: 123, visible: visible, eligible: visible)
    }
    scan.focus = .observed(42)
    scan.windows[42] = AXUIElementCreateApplication(123)
    #expect(needsRecheck())
    scan.windows[43] = AXUIElementCreateApplication(456)
    #expect(!needsRecheck())
    scan.focus = .observed(nil)
    #expect(needsRecheck())
    #expect(!scan.needsRecheck(frontmost: 123, visible: [:], eligible: visible))
}

@Test func `recheck backoff only consumes attempts after scheduled deadlines`() {
    var backoff = RecheckBackoff()
    let visible: [CGWindowID: pid_t] = [42: 123]

    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 10)
    #expect(backoff.attempts == 0)
    #expect(backoff.nextAttemptAt == 11)
    #expect(!backoff.isPending(at: 10.9))
    #expect(backoff.isPending(at: 11))

    // Unrelated scans before the deadline must not consume retries or push the deadline back.
    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 10.2)
    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 10.9)
    #expect(backoff.attempts == 0)
    #expect(backoff.nextAttemptAt == 11)

    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 11)
    #expect(backoff.attempts == 1)
    #expect(backoff.nextAttemptAt == 13)

    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 13)
    #expect(backoff.attempts == 2)
    #expect(backoff.nextAttemptAt == 17)

    backoff.update(needsRecheck: true, frontmost: 123, visible: visible, now: 17)
    #expect(backoff.attempts == 3)
    #expect(backoff.nextAttemptAt == .infinity)
    #expect(!backoff.isPending(at: 100))

    // A new context resets the backoff schedule.
    backoff.update(needsRecheck: true, frontmost: 456, visible: visible, now: 17.5)
    #expect(backoff.attempts == 0)
    #expect(backoff.nextAttemptAt == 18.5)

    // Recovery resets the backoff state.
    backoff.update(needsRecheck: false, frontmost: 456, visible: visible, now: 18)
    #expect(backoff.attempts == 0)
    #expect(backoff.nextAttemptAt == .infinity)
}

@available(macOS 27, *)
@Test func `only a visible WindowManager backdrop covering a display suspends tiling`() {
    let bounds = CGRect(x: -1440, y: -200, width: 1440, height: 900)
    let screens: [CGDirectDisplayID: DisplayArea] = [
        1: DisplayArea(bounds: initial, viewport: initial),
        2: DisplayArea(bounds: bounds, viewport: bounds.insetBy(dx: 6, dy: 6))
    ]

    func detected(
        owner: String = "WindowManager",
        layer: Int = 19,
        visible: Bool = true,
        frame: CGRect = bounds
    ) -> Bool {
        let inventory = WindowInventory([[
            kCGWindowOwnerPID as String: pid_t(12345),
            kCGWindowNumber as String: CGWindowID(42),
            kCGWindowOwnerName as String: owner,
            kCGWindowLayer as String: layer,
            kCGWindowIsOnscreen as String: visible,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
            kCGWindowAlpha as String: 1.0
        ]], screens: screens)
        return inventory.hasMissionControlBackdrop
    }

    #expect(detected())
    #expect(!detected(owner: "Dock", layer: 20))
    #expect(!detected(owner: "Dock"))
    #expect(!detected(layer: 0))
    #expect(!detected(visible: false))
    #expect(!detected(frame: bounds.insetBy(dx: 6, dy: 6)))
}

@Test func `rounded height preserves learned width while moving across a viewport`() {
    let actual = CGRect(x: 0, y: 0, width: 900, height: 699)
    var placement = WindowPlacement(frame: actual)
    for step in 0 ... 2 {
        let target = CGRect(x: step, y: 0, width: 1200, height: 700)
        _ = placement.move(to: target, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success })
        placement.observe(actual.offsetBy(dx: CGFloat(step), dy: 0))
    }
    #expect(placement.constrainedWidth(for: 1200) == 900)
}
