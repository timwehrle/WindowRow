import Testing

@MainActor
@Test func `denied access never requests layout`() async {
    let manager = WindowManager(
        trusted: { false },
        refresh: { _ in
            Issue.record("Layout requested without permission")
        }
    )
    await manager.start()
    manager.update()
    #expect(manager.state == .setup)
}

@MainActor
@Test func `pause resume and permission loss`() async throws {
    var allowed = true
    var requests: [Double] = []
    let manager = WindowManager(trusted: { allowed }, refresh: { requests.append($0) })
    defer { manager.pause() }
    await manager.start()
    try #require(manager.state == .running)
    #expect(requests == [23])
    manager.pause()
    manager.update()
    #expect(manager.state == .paused)
    #expect(requests == [23])
    await manager.start()
    #expect(manager.state == .running)
    #expect(requests == [23, 23])
    allowed = false
    manager.update()
    #expect(manager.state == .setup)
    #expect(requests == [23, 23])
}

@Test func `rapid focus selects only the final target and tolerates delayed activation`() {
    var focus = FocusCoordinator()
    focus.select(FocusTarget(id: 1, pid: 10))
    #expect(focus.takeTarget()?.id == 1)
    for id in 2 ... 100 {
        focus.select(FocusTarget(id: UInt32(id), pid: 20))
    }
    #expect(!focus.shouldYield(to: 10, navigating: true))
    #expect(!focus.shouldYield(to: 20, navigating: false))
    #expect(focus.shouldYield(to: 30, navigating: false))
    #expect(focus.takeTarget()?.id == 100)
    #expect(focus.takeTarget() == nil)
    focus.didScan()
    #expect(focus.shouldYield(to: 20, navigating: true))
}
