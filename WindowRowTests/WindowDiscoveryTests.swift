import ApplicationServices
import Foundation
import Testing
@testable import WindowRow

private let startFrame = CGRect(x: 10, y: 30, width: 750, height: 500)
private let desired = CGRect(x: 0, y: 0, width: 600, height: 800)

private func signature(
    _ owners: [CGWindowID: pid_t], frontmost: pid_t? = 10, spaces: DisplaySpaces = .empty
) -> Desktop.IdleSignature {
    Desktop.IdleSignature(
        spaces: spaces, bounds: owners.mapValues { _ in startFrame }, owners: owners,
        existing: Set(owners.keys), screens: [:], frontmost: frontmost,
        settings: Settings(), voiceOverEnabled: false
    )
}

@Test func `one creation queries only its owner and retains the other apps`() throws {
    let element = AXUIElementCreateApplication(10)
    let other = AXUIElementCreateApplication(20)
    let baseline = Desktop.Scan(windows: [1: element, 2: other], groups: [1: [1, 2]], enhancedApplications: [20])
    let discovery = WindowDiscovery(signature: signature([1: 10, 2: 20]), scan: baseline)
    let retry = try #require(discovery.refreshPIDs(for: signature([1: 10, 2: 20]), reason: .recheck(10)))
    #expect(retry.isEmpty)
    let current = signature([1: 10, 2: 20, 3: 10])
    let refresh = try #require(discovery.refreshPIDs(for: current, reason: .created(10)))
    #expect(refresh == [10])
    let cached = discovery.retained(for: 20)
    #expect(cached.groups == [1: [2]])
    #expect(Set(cached.windows.keys) == [2])
    #expect(cached.enhancedApplications == [20])
    var merged = discovery.retained(for: 10)
    merged.merge(Desktop.Scan(windows: [3: element], groups: [1: [3]]))
    #expect(merged.groups == [1: [1, 3]])
    #expect(discovery.newWindows(in: merged, owners: current.owners, spaces: .empty) == [3])
}

@Test func `bursts and owner changes refresh only affected apps`() throws {
    let discovery = WindowDiscovery(signature: signature([1: 10, 2: 20, 3: 30]), scan: Desktop.Scan())
    let burst = signature([1: 10, 2: 20, 3: 30, 4: 10, 5: 10])
    let refresh = try #require(discovery.refreshPIDs(for: burst, reason: .created(10)))
    #expect(refresh == [10])
    let replaced = signature([1: 20, 2: 20, 3: 30, 4: 10])
    let replacement = try #require(discovery.refreshPIDs(for: replaced, reason: .created(10)))
    #expect(replacement == [10, 20])
}

@Test func `Space changes and recovery polls rebuild membership even with unchanged geometry`() {
    let current = signature([1: 10])
    let discovery = WindowDiscovery(signature: current, scan: Desktop.Scan())
    let switched = signature([1: 10], spaces: DisplaySpaces(active: [:], live: [SpaceID(rawValue: 42)]))
    #expect(discovery.refreshPIDs(for: switched, reason: .inventoryChanged) == nil)
    #expect(discovery.refreshPIDs(for: current, reason: .poll) == nil)
    #expect(discovery.refreshPIDs(for: current, reason: .spaceChanged) == nil)
    #expect(discovery.refreshPIDs(for: current, reason: .recheck(10)) == [10])
}

@Test func `restoration during settling cannot teach a width or float a window`() {
    var placement = WindowPlacement(frame: startFrame, settlingFrom: 1)
    for time in [1.01, 1.12] {
        let result = placement.move(
            to: desired, now: time, setSize: { _ in .success }, setPosition: { _ in .success }
        )
        #expect(result == .success)
        #expect(placement.frame == desired)
        #expect(placement.observedFrame == startFrame)
        placement.readBackSize(startFrame.size, final: true)
        placement.observe(startFrame, now: time + 0.01)
        #expect(placement.constrainedWidth(for: 600) == nil)
        #expect(placement.floatingConstraint() == nil)
    }
    placement.observe(startFrame, now: 1.36)
    #expect(placement.settlingUntil == nil)
    #expect(placement.floatingConstraint() == nil)
    var writes = 0
    _ = placement.move(
        to: desired, now: 1.36,
        setSize: { _ in
            writes += 1
            return .success
        },
        setPosition: { _ in .success }
    )
    #expect(writes == 1)
}

@Test func `new windows settle independently and keep their original deadline`() throws {
    var renderer = WindowRenderer()
    let handle = AXUIElementCreateApplication(10)
    var visible = WindowInventory([])
    visible.owners = [1: 10, 2: 10]
    visible.bounds = [1: startFrame, 2: startFrame]
    renderer.observe([1: handle], visible: visible, newlyCreated: [1])
    let first = try #require(renderer.nextSettlement)
    renderer.observe([1: handle, 2: handle], visible: visible, newlyCreated: [2])
    #expect(renderer.nextSettlement == first)
    #expect(renderer.placements[2]?.settlingUntil != nil)
    renderer.observe([2: handle], visible: visible)
    #expect(renderer.nextSettlement == renderer.placements[2]?.settlingUntil)
}

@Test func `a resize that shifts the origin gets a single correction`() {
    var placement = WindowPlacement(frame: startFrame)
    var positions: [CGPoint] = []
    _ = placement.move(
        to: desired, now: 0, setSize: { _ in .success },
        setPosition: { point in
            positions.append(point)
            return .success
        }
    )
    let result = placement.verifyOrigin(
        desired.origin, setPosition: { point in
            positions.append(point)
            return .success
        },
        readPosition: { startFrame.origin }
    )
    #expect(result == .success)
    #expect(positions == [desired.origin, desired.origin])
}

@Test func `incremental discovery retains frontmost focus until owner or visibility changes`() {
    let baseline = Desktop.Scan(focus: .observed(1))
    let discovery = WindowDiscovery(signature: signature([1: 10, 2: 20], frontmost: 10), scan: baseline)
    #expect(discovery.retainedFocus(frontmost: 10, visible: [1: 10, 2: 20]).window() == 1)
    #expect(discovery.retainedFocus(frontmost: 20, visible: [1: 10, 2: 20]).window() == nil)
    #expect(discovery.retainedFocus(frontmost: 10, visible: [2: 20]).window() == nil)
    #expect(discovery.retainedFocus(frontmost: 10, visible: [1: 20, 2: 20]).window() == nil)
}

@Test func `placements persist across off-Space switches until the window closes`() {
    var renderer = WindowRenderer()
    let handle = AXUIElementCreateApplication(10)
    var spaceOne = WindowInventory([])
    spaceOne.existing = [1, 2]
    spaceOne.owners = [1: 10]
    spaceOne.bounds = [1: startFrame]
    renderer.observe([1: handle], visible: spaceOne)
    #expect(renderer.placements[1] != nil)

    // Window 1 moves off-Space (still in existing, not in bounds/owners).
    var spaceTwo = WindowInventory([])
    spaceTwo.existing = [1, 2]
    spaceTwo.owners = [2: 20]
    spaceTwo.bounds = [2: desired]
    renderer.observe([2: handle], visible: spaceTwo)
    #expect(renderer.placements[1]?.observedFrame == startFrame)
    #expect(renderer.placements[2]?.observedFrame == desired)

    // Once window 1 actually closes (absent from existing), its placement is evicted.
    spaceTwo.existing = [2]
    renderer.observe([2: handle], visible: spaceTwo)
    #expect(renderer.placements[1] == nil)
    #expect(renderer.placements[2] != nil)
}
