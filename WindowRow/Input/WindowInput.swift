import AppKit
import CoreGraphics

enum WindowAction: Equatable, Sendable {
    case focus(Int)
    case width([Direction])

    enum Direction: Sendable { case increase, decrease }

    static let increaseWidth = WindowAction.width([.increase])
    static let decreaseWidth = WindowAction.width([.decrease])

    func enqueue(in actions: inout [WindowAction]) {
        switch (actions.last, self) {
        case let (.focus(previous), .focus(delta)):
            actions.removeLast()

            if previous + delta != 0 { actions.append(.focus(previous + delta)) }
        case let (.width(previous), .width(steps)):
            // From a manual width, increasing then decreasing can land on
            // a different preset. Preserve order while batching the layout.
            actions[actions.count - 1] = .width(previous + steps)
        default:
            actions.append(self)
        }
    }
}

/// Use a single session tap so a strip gesture doesn't also scroll the app underneath.
@MainActor
enum WindowInput {
    private static var recordingMonitor: Any?

    static func recordShortcut(_ handle: @escaping (NSEvent) -> Void) {
        stopRecording()
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    static func stopRecording() {
        if let recordingMonitor {
            NSEvent.removeMonitor(recordingMonitor)
            self.recordingMonitor = nil
        }
    }

    private static var tap: CFMachPort?
    private static var shortcuts = Settings.Shortcuts()
    private static var handler: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    private static var perform: ((WindowAction) -> Bool)?

    nonisolated static func action(for event: CGEvent, shortcuts: Settings.Shortcuts) -> WindowAction? {
        guard event.type == .keyDown,
              let shortcut = Shortcut(
                  keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), modifiers: event.flags
              )
        else { return nil }

        if shortcut == shortcuts.previousWindow { return .focus(-1) }

        if shortcut == shortcuts.nextWindow { return .focus(1) }

        if shortcut == shortcuts.increaseWidth { return .increaseWidth }

        if shortcut == shortcuts.decreaseWidth { return .decreaseWidth }

        return nil
    }

    static func updateShortcuts(_ updated: Settings.Shortcuts) {
        shortcuts = updated
    }

    static func start(
        shortcuts: Settings.Shortcuts,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: @escaping (CGPoint, ScrollGesture.Sample) -> Bool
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
        self.shortcuts = shortcuts
        perform = onAction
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

        if recordingMonitor == nil, let action = action(for: event, shortcuts: shortcuts) {
            return perform?(action) == true
        }

        guard let sample = ScrollGesture.Sample(event) else { return false }

        return handler?(event.location, sample) == true
    }

    static func stop() {
        if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
        perform = nil
        handler = nil
    }
}
