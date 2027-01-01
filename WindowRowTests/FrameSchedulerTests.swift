import ApplicationServices
import Foundation
import os
import Testing
@testable import WindowRow

private let initial = CGRect(x: 0, y: 0, width: 800, height: 600)
private let target = initial.offsetBy(dx: 20, dy: 0)

@Test func `enhanced accessibility is restored once per motion and on timeout`() async throws {
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    var scheduler = FrameScheduler { pid in
        calls.withLock { $0.append("suspend \(pid)") }
        return { calls.withLock { $0.append("restore \(pid)") } }
    }
    let placements = [CGWindowID(1): WindowPlacement(frame: initial)]
    let move = FrameMove(id: 1, pid: 40, frame: initial) { _, _ in .success }
    for _ in 0 ..< 5 {
        scheduler.enqueue(move)
        scheduler.submit(placements: placements, enhancedApplications: [40])
        _ = try await scheduler.waitForResults()
    }
    #expect(calls.withLock { $0 } == ["suspend 40"])
    scheduler.finishMotion()
    scheduler.finishMotion()
    scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: target) { _, _ in .cannotComplete })
    scheduler.submit(placements: placements, enhancedApplications: [40])
    _ = try await scheduler.waitForResults()
    #expect(calls.withLock { $0 } == ["suspend 40", "restore 40", "suspend 40", "restore 40"])
}

@Test func `cancelling an active motion restores accessibility after the writer exits`() async throws {
    let events = OSAllocatedUnfairLock(initialState: [String]())
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var scheduler = FrameScheduler { _ in
        { events.withLock { $0.append("restored") } }
    }
    scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: target) { _, _ in
        events.withLock { $0.append("writing") }
        guard release.wait(timeout: .now() + 2) == .success else { return .cannotComplete }

        events.withLock { $0.append("finished") }
        return .success
    })
    scheduler.submit(placements: [1: .init(frame: initial)], enhancedApplications: [40])
    let deadline = ContinuousClock.now + .seconds(1)
    while events.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    scheduler.discardPending()
    #expect(events.withLock { $0 } == ["writing"])
    release.signal()

    if let group = scheduler.restorationGroup {
        await withCheckedContinuation { continuation in
            group.notify(queue: .global()) { continuation.resume() }
        }
    }
    #expect(events.withLock { $0 } == ["writing", "finished", "restored"])
}

@Test func `a managed app can recover within the same scan after one timeout`() throws {
    var attempts = 0
    let middle = try WindowRecovery.scan(previouslyManaged: true) { () throws(AXTimeout) -> CGWindowID in
        attempts += 1

        if attempts == 1 { throw AXTimeout() }
        return 2
    }
    #expect(middle == 2)
    #expect(attempts == 2)
}

@Test(arguments: [true, false])
func `unresponsive apps get at most one extra probe`(managed: Bool) {
    var attempts = 0
    #expect(throws: AXTimeout.self) {
        try WindowRecovery.scan(previouslyManaged: managed) { () throws(AXTimeout) in
            attempts += 1
            throw AXTimeout()
        }
    }
    #expect(attempts == (managed ? 2 : 1))
}

@Test func `restoration waits for ordinary writes already inside Accessibility`() async throws {
    let entered = OSAllocatedUnfairLock(initialState: false)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    var scheduler = FrameScheduler()
    scheduler.enqueue(FrameMove(id: 1, pid: 40, frame: target) { _, _ in
        entered.withLock { $0 = true }
        return release.wait(timeout: .now() + 2) == .success ? .success : .cannotComplete
    })
    scheduler.submit(placements: [1: .init(frame: initial)])
    let deadline = ContinuousClock.now + .seconds(1)
    while !entered.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(entered.withLock { $0 })
    scheduler.discardPending()
    let writes = try #require(scheduler.pendingWrites)
    release.signal()
    await withCheckedContinuation { continuation in
        writes.notify(queue: .global()) { continuation.resume() }
    }
    #expect(scheduler.collect().first?.first?.error == .success)
}
