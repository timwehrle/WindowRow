import Carbon.HIToolbox
import CoreGraphics

/// Use a single session tap so a strip gesture doesn't also scroll the app underneath.
@MainActor
enum WindowInput {
    private static var gesture = ScrollGesture()
    private static var tap: CFMachPort?
    private static var handler: ((CGPoint, Int, Bool) -> Void)?
    private static var cycle: ((Int) -> Bool)?

    nonisolated static func steps(for event: CGEvent) -> Int? {
        guard event.type == .keyDown,
              event.flags.intersection([.maskAlternate, .maskControl, .maskCommand, .maskShift])
              == [.maskControl, .maskAlternate]
        else { return nil }

        switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
        case kVK_LeftArrow: return -1
        case kVK_RightArrow: return 1
        default: return nil
        }
    }

    static func start(
        onCycle: @escaping (Int) -> Bool,
        onScroll: @escaping (CGPoint, Int, Bool) -> Void
    ) -> Bool {
        stop()
        let events: CGEventMask = (1 << CGEventType.scrollWheel.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: events,
            callback: { _, type, event, _ in
                // The tap source is installed exclusively on the main run loop.
                let consumed = MainActor.assumeIsolated { WindowInput.handle(type, event: event) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: nil
        )
        guard let port = eventTap, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            if let eventTap {
                CFMachPortInvalidate(eventTap)
            }
            return false
        }

        tap = port
        cycle = onCycle
        handler = onScroll
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Return true only for events consumed by Window Row.
    private static func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout, let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        if let steps = steps(for: event) {
            return cycle?(steps) == true
        }

        guard let sample = ScrollGesture.Sample(event) else { return false }

        let amount = gesture.delta(sample)

        if amount != 0 {
            handler?(event.location, amount, sample.precise)
        }
        return true
    }

    static func stop() {
        if let tap {
            CFMachPortInvalidate(tap)
        }
        gesture = ScrollGesture()
        tap = nil
        cycle = nil
        handler = nil
    }
}
