import CoreGraphics
import Foundation
import os
import Testing
@testable import WindowRow

@Test func `only option scroll moves the strip and locks the swipe axis`() throws {
    let event = try #require(
        CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel,
            wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0
        )
    )
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -37)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 3)
    event.flags = []
    #expect(ScrollGesture.Sample(event) == nil)
    event.flags = [.maskCommand, .maskAlternate]
    #expect(ScrollGesture.Sample(event) == nil)
    #expect(ScrollGesture.Sample(event, modifier: .none) == nil)
    event.flags = .maskCommand
    #expect(ScrollGesture.Sample(event, modifier: .command) != nil)
    event.flags = .maskAlternate
    var gesture = ScrollGesture()
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == 37)

    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -1)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 4)
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == 1)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == -4)
}

@Test func `mouse wheel moves in both directions`() throws {
    let event = try #require(
        CGEvent(
            scrollWheelEvent2Source: nil, units: .line,
            wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
        )
    )
    event.flags = .maskAlternate
    var gesture = ScrollGesture()
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == -60)
    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -2)
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == 120)
}

@Test func `window shortcuts respect modifiers and remapping`() throws {
    let defaults = Settings.Shortcuts()
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: true))
    for flags: CGEventFlags in [[], .maskControl, .maskAlternate, [.maskCommand, .maskAlternate]] {
        event.flags = flags
        #expect(WindowInput.action(for: event, shortcuts: defaults) == nil)
    }
    event.flags = [.maskControl, .maskAlternate, .maskSecondaryFn, .maskNumericPad]
    #expect(WindowInput.action(for: event, shortcuts: defaults) == .focus(-1))
    event.setIntegerValueField(.keyboardEventKeycode, value: 124)
    #expect(WindowInput.action(for: event, shortcuts: defaults) == .focus(1))
    event.type = .keyUp
    #expect(WindowInput.action(for: event, shortcuts: defaults) == nil)

    event.type = .keyDown
    event.flags = [.maskControl, .maskAlternate, .maskShift]
    #expect(WindowInput.action(for: event, shortcuts: defaults) == nil)

    var custom = Settings.Shortcuts()
    custom[.previousWindow] = Shortcut(configString: "cmd+shift+h")
    custom[.nextWindow] = nil
    custom[.decreaseWidth] = nil
    custom[.increaseWidth] = Shortcut(configString: "cmd+comma")
    custom[.toggleFloating] = nil
    custom[.toggleFullWidth] = Shortcut(configString: "alt+f")
    custom[.togglePause] = Shortcut(configString: "ctrl+alt+p")
    event.flags = [.maskControl, .maskAlternate]
    #expect(WindowInput.action(for: event, shortcuts: custom) == nil)
    event.setIntegerValueField(.keyboardEventKeycode, value: 4)
    event.flags = [.maskCommand, .maskShift]
    #expect(WindowInput.action(for: event, shortcuts: custom) == .focus(-1))
    event.setIntegerValueField(.keyboardEventKeycode, value: 43)
    event.flags = .maskCommand
    #expect(WindowInput.action(for: event, shortcuts: custom) == .increaseWidth)
    event.setIntegerValueField(.keyboardEventKeycode, value: 3)
    event.flags = .maskAlternate
    #expect(WindowInput.action(for: event, shortcuts: defaults) == .toggleFloating)
    #expect(WindowInput.action(for: event, shortcuts: custom) == .toggleFullWidth)
    event.setIntegerValueField(.keyboardEventKeycode, value: 35)
    event.flags = [.maskControl, .maskAlternate]
    #expect(WindowInput.action(for: event, shortcuts: custom) == .togglePause)
}

@Test func `focus scrolling advances once per swipe and ignores momentum`() throws {
    let event = try #require(CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel,
        wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0
    ))
    event.flags = .maskAlternate
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    var gesture = ScrollGesture()
    func step(_ x: Int64, phase: Int64 = 2, momentum: Int64 = 0) throws -> Int {
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: x)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try gesture.focusStep(#require(ScrollGesture.Sample(event)))
    }

    #expect(try step(-3, phase: 1) == 0)
    #expect(try step(-22) == 1)
    event.timestamp += 300_000_000
    #expect(try step(-100) == 0)
    #expect(try step(40, phase: 1) == -1)
    event.timestamp += 300_000_000
    #expect(try step(80, phase: 0, momentum: 1) == 0)
    #expect(try gesture.delta(#require(ScrollGesture.Sample(event))) == -80)
}

@Test func `mouse wheel focus limits rapid steps but reverses immediately`() throws {
    let event = try #require(CGEvent(
        scrollWheelEvent2Source: nil, units: .line,
        wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
    ))
    event.flags = .maskAlternate
    var gesture = ScrollGesture()
    #expect(try gesture.focusStep(#require(ScrollGesture.Sample(event))) == -1)
    for _ in 0 ..< 3 {
        event.timestamp += 50_000_000
        #expect(try gesture.focusStep(#require(ScrollGesture.Sample(event))) == 0)
    }
    event.timestamp += 50_000_000
    #expect(try gesture.focusStep(#require(ScrollGesture.Sample(event))) == -1)

    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -6)
    #expect(try gesture.focusStep(#require(ScrollGesture.Sample(event))) == 1)
    #expect(try gesture.focusStep(#require(ScrollGesture.Sample(event))) == 0)
}

@Test func `queued widths preserve reversals and never cross a focus change`() {
    var queue: [WindowAction] = []
    let actions: [WindowAction] = [.increaseWidth, .decreaseWidth, .focus(1), .focus(1), .increaseWidth, .increaseWidth]
    for action in actions {
        action.enqueue(in: &queue)
    }
    #expect(queue == [.width([.increase, .decrease]), .focus(2), .width([.increase, .increase])])
}

@MainActor
@Test func `input routing passes through disabled and recorded shortcuts without delivering stale actions`(
) async throws {
    let routing = InputSession.Routing(lookup: Settings.Shortcuts().lookupTable, modifier: .option, recording: false)
    var actions: [WindowAction] = []
    let session = InputSession(routing: routing) { _, event in
        if case let .action(action) = event { actions.append(action) }
    }
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: true))
    event.flags = [.maskControl, .maskAlternate]
    #expect(session.consume(.keyDown, event))
    session.routing.withLock { $0.shortcuts = false }
    #expect(!session.consume(.keyDown, event))
    session.routing.withLock {
        $0.shortcuts = true
        $0.recording = true
    }
    #expect(!session.consume(.keyDown, event))
    #expect(!session.consume(.tapDisabledByTimeout, event))
    #expect(!session.consume(.tapDisabledByUserInput, event))
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
    #expect(actions == [.focus(-1)])
}

@Test func `stopping input releases a sleeping or starting worker promptly`() async throws {
    for delay in [0, 30] {
        let session = InputSession(routing: .init(lookup: [:], modifier: .none, recording: false)) { _, _ in }
        var context = CFMachPortContext()
        let port = try #require(CFMachPortCreate(nil, { _, _, _, _ in }, &context, nil))
        let worker = try #require(session.startWorker(tap: port))

        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        session.stop()
        session.stop()
        let deadline = ContinuousClock.now + .milliseconds(400)
        while !worker.isFinished, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(worker.isFinished)
        #expect(!CFMachPortIsValid(port))
    }
}
