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
