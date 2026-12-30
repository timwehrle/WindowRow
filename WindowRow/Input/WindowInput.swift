import AppKit
import CoreGraphics
import os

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
    func setRouting(shortcuts: Bool, scrollAreas: [CGRect])
    func recordShortcut(_ handle: @escaping (NSEvent) -> Void)
    func stopRecording()
}

extension WindowInputManaging {
    func setRouting(shortcuts: Bool, scrollAreas: [CGRect]) {}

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
    private var session: InputSession?
    private var handler: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    private var perform: ((WindowAction) -> Bool)?

    deinit { session?.stop() }

    func recordShortcut(_ handle: @escaping (NSEvent) -> Void) {
        stopRecording()
        session?.routing.withLock { $0.recording = true }
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    func stopRecording() {
        if let recordingMonitor {
            NSEvent.removeMonitor(recordingMonitor)
            self.recordingMonitor = nil
            session?.routing.withLock { $0.recording = false }
        }
    }

    nonisolated static func action(for event: CGEvent, shortcuts: Settings.Shortcuts) -> WindowAction? {
        action(for: event, lookup: shortcuts.lookupTable)
    }

    fileprivate nonisolated static func action(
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
        session?.routing.withLock {
            $0.lookup = shortcuts.lookupTable
            $0.modifier = scrollModifier
        }
    }

    func setRouting(shortcuts: Bool, scrollAreas: [CGRect]) {
        session?.routing.withLock {
            $0.shortcuts = shortcuts
            $0.scrollAreas = scrollAreas
        }
    }

    func start(
        shortcuts: Settings.Shortcuts,
        scrollModifier: ScrollModifier,
        interceptScroll: Bool,
        onAction: @escaping (WindowAction) -> Bool,
        onScroll: ((CGPoint, ScrollGesture.Sample) -> Bool)?
    ) -> Bool {
        stop()
        let routing = InputSession.Routing(
            lookup: shortcuts.lookupTable, modifier: scrollModifier, recording: recordingMonitor != nil
        )
        let next = InputSession(routing: routing) { [weak self] source, event in
            guard let self, session === source else { return }

            switch event {
            case let .action(action): _ = perform?(action)
            case let .scroll(point, sample): _ = handler?(point, sample)
            }
        }
        guard next.start(scroll: interceptScroll && onScroll != nil) else { return false }

        session = next
        perform = onAction
        handler = onScroll
        return true
    }

    func stop() {
        session?.stop()
        session = nil
        perform = nil
        handler = nil
    }
}

/// The run loop retains the session until the tap is invalidated. Only immutable
/// input samples cross to AppKit. The callback never waits for the main actor.
final class InputSession: Sendable {
    struct Routing: Sendable {
        var lookup: [Shortcut: ShortcutAction]
        var modifier: ScrollModifier
        var recording: Bool
        var shortcuts = true
        var scrollAreas: [CGRect] = []
    }

    enum Event: Sendable {
        case action(WindowAction)
        case scroll(CGPoint, ScrollGesture.Sample)
    }

    let routing: OSAllocatedUnfairLock<Routing>
    private let deliver: @MainActor @Sendable (InputSession, Event) -> Void
    /// Only the worker runs the loop. Publication and teardown share a lock
    /// because stop can race thread startup. CF permits cross-thread stop/invalidation.
    private struct Worker {
        var tap: CFMachPort?
        var source: CFRunLoopSource?
        var loop: CFRunLoop?
    }

    private let workerState = OSAllocatedUnfairLock(uncheckedState: Worker())

    init(routing: Routing, deliver: @escaping @MainActor @Sendable (InputSession, Event) -> Void) {
        self.routing = OSAllocatedUnfairLock(initialState: routing)
        self.deliver = deliver
    }

    func start(scroll: Bool) -> Bool {
        var events: CGEventMask = 1 << CGEventType.keyDown.rawValue

        if scroll { events |= 1 << CGEventType.scrollWheel.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: events,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }

                let session = Unmanaged<InputSession>.fromOpaque(context).takeUnretainedValue()
                return session.consume(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        CGEvent.tapEnable(tap: tap, enable: true)
        return startWorker(tap: tap) != nil
    }

    func startWorker(tap: CFMachPort) -> Thread? {
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }

        workerState.withLockUnchecked { $0 = Worker(tap: tap, source: source) }
        let worker = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            let current = workerState.withLockUnchecked { state in
                if state.tap != nil { state.loop = loop }
                return state
            }
            guard let source = current.source, let tap = current.tap else { return }

            CFRunLoopAddSource(loop, source, .defaultMode)
            // The event tap's unretained callback context must outlive the last delivery.
            withExtendedLifetime(self) {
                while CFMachPortIsValid(tap) {
                    autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, true) }
                }
                CFRunLoopRemoveSource(loop, source, .defaultMode)
            }
        }
        worker.name = "Window Row Input"
        worker.qualityOfService = .userInteractive
        worker.start()
        return worker
    }

    func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = workerState.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let state = routing.withLock { $0 }
        let sample: Event

        if !state.recording, let action = WindowInput.action(for: event, lookup: state.lookup) {
            guard state.shortcuts || action == .togglePause else { return false }

            if action == .toggleFloating, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            sample = .action(action)
        } else if let scroll = ScrollGesture.Sample(event, modifier: state.modifier),
                  state.scrollAreas.contains(where: { $0.contains(event.location) })
        {
            sample = .scroll(event.location, scroll)
        } else {
            return false
        }
        DispatchQueue.main.async { [self] in deliver(self, sample) }
        return true
    }

    func stop() {
        let worker = workerState.withLockUnchecked { current in
            defer { current = Worker() }
            return current
        }

        if let tap = worker.tap { CFMachPortInvalidate(tap) }

        if let loop = worker.loop { CFRunLoopStop(loop) }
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
