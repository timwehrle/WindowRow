import AppKit
import CoreGraphics

enum WindowAction: Equatable, Sendable {
    case focus(Int)
    case focusEdge(Edge)
    case move(Int)
    case width([Direction])
    case toggleFloating
    case toggleFullWidth
    case center
    case togglePause

    enum Direction: Sendable { case increase, decrease }
    enum Edge: Sendable { case first, last }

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

@MainActor
protocol WindowInputManaging: AnyObject {
    @discardableResult
    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier,
        interceptScroll: Bool,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    ) -> Bool

    func update(shortcuts: Settings.Shortcuts, scrollModifier: ScrollModifier)
    func stop()
    func recordShortcut(_ handle: @escaping (NSEvent) -> Void)
    func stopRecording()
}

extension WindowInputManaging {
    @discardableResult
    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier = .option,
        interceptScroll: Bool = true,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)? = nil
    ) -> Bool {
        start(
            shortcuts: shortcuts,
            scrollModifier: scrollModifier,
            interceptScroll: interceptScroll,
            onAction: onAction,
            onScroll: onScroll
        )
    }
}

/// Use a single session tap so a strip gesture doesn't also scroll the app underneath.
@MainActor
final class WindowInput: WindowInputManaging {
    private var recordingMonitor: Any?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var lookup: [Shortcut: ShortcutAction] = Settings.Shortcuts().lookupTable
    private var scrollModifier = ScrollModifier.option
    private var handler: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    private var perform: ((WindowAction) -> Bool)?

    func recordShortcut(_ handle: @escaping (NSEvent) -> Void) {
        stopRecording()
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    func stopRecording() {
        if let recordingMonitor {
            NSEvent.removeMonitor(recordingMonitor)
            self.recordingMonitor = nil
        }
    }

    nonisolated static func action(for event: CGEvent, shortcuts: Settings.Shortcuts) -> WindowAction? {
        action(for: event, lookup: shortcuts.lookupTable)
    }

    private nonisolated static func action(
        for event: CGEvent,
        lookup: [Shortcut: ShortcutAction]
    ) -> WindowAction? {
        guard event.type == .keyDown,
              let shortcut = Shortcut(
                  keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), modifiers: event.flags
              )
        else { return nil }

        return lookup[shortcut]?.windowAction
    }

    func update(shortcuts: Settings.Shortcuts, scrollModifier: ScrollModifier) {
        lookup = shortcuts.lookupTable
        self.scrollModifier = scrollModifier
    }

    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier,
        interceptScroll: Bool,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    ) -> Bool {
        stop()
        var events: CGEventMask = 1 << CGEventType.keyDown.rawValue

        if interceptScroll {
            events |= 1 << CGEventType.scrollWheel.rawValue
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: events,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }

                let input = Unmanaged<WindowInput>.fromOpaque(userInfo).takeUnretainedValue()
                // The tap source is installed exclusively on the main run loop.
                let consumed = MainActor.assumeIsolated { input.handle(type, event: event) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: userInfo
        )
        guard let port = eventTap, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            if let eventTap {
                CFMachPortInvalidate(eventTap)
            }
            return false
        }

        tap = port
        runLoopSource = source
        lookup = shortcuts.lookupTable
        self.scrollModifier = scrollModifier
        perform = onAction
        handler = onScroll
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Return true only for events consumed by Window Row.
    private func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout, let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        if recordingMonitor == nil, let action = Self.action(for: event, lookup: lookup) {
            if action == .toggleFloating, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }

            return perform?(action) == true
        }

        guard let handler, let sample = ScrollGesture.Sample(event, modifier: scrollModifier) else { return false }

        return handler(event.location, sample)
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        runLoopSource = nil

        if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
        perform = nil
        handler = nil
    }
}

@MainActor
final class DisabledWindowInput: WindowInputManaging {
    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier,
        interceptScroll: Bool,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    ) -> Bool {
        false
    }

    func update(shortcuts: Settings.Shortcuts, scrollModifier: ScrollModifier) {}
    func stop() {}
    func recordShortcut(_ handle: @escaping (NSEvent) -> Void) {}
    func stopRecording() {}
}
