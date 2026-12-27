import CoreGraphics
import Testing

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

@Test func `only control option arrows cycle windows`() throws {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 123, keyDown: true))
    for flags: CGEventFlags in [
        [], .maskControl, .maskAlternate, [.maskCommand, .maskAlternate],
        [.maskControl, .maskAlternate, .maskShift]
    ] {
        key.flags = flags
        #expect(WindowInput.steps(for: key) == nil)
    }
    key.flags = [.maskControl, .maskAlternate, .maskSecondaryFn, .maskNumericPad]
    #expect(WindowInput.steps(for: key) == -1)
    key.setIntegerValueField(.keyboardEventKeycode, value: 124)
    #expect(WindowInput.steps(for: key) == 1)
    key.type = .keyUp
    #expect(WindowInput.steps(for: key) == nil)
    key.type = .keyDown
    key.setIntegerValueField(.keyboardEventKeycode, value: 48)
    #expect(WindowInput.steps(for: key) == nil)
}
