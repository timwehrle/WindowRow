import ApplicationServices
import Foundation

extension Notification.Name {
    static let windowFocusChanged = Notification.Name("WindowRow.windowFocusChanged")
    static let windowStructureChanged = Notification.Name("WindowRow.windowStructureChanged")
}

/// Workspace notifications cover app switches. Only the active app needs an
/// observer for focus changes between its own windows.
actor FocusObserver {
    private var current: (pid: pid_t, observer: AXObserver)?

    func observe(_ pid: pid_t?) {
        guard current?.pid != pid else { return }

        if let current {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(current.observer), .commonModes)
            self.current = nil
        }
        guard let pid, pid != getpid() else { return }

        var observer: AXObserver?
        let result = AXObserverCreate(pid, { _, _, notification, _ in
            let name: Notification.Name = (notification as String) == kAXFocusedWindowChangedNotification
                ? .windowFocusChanged
                : .windowStructureChanged
            NotificationCenter.default.post(name: name, object: nil)
        }, &observer)
        guard result == .success, let observer else { return }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, nil) == .success
        else { return }

        _ = AXObserverAddNotification(observer, app, kAXWindowCreatedNotification as CFString, nil)
        _ = AXObserverAddNotification(observer, app, kAXUIElementDestroyedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        current = (pid, observer)
    }
}

/// Only the latest selection is raised once navigation and motion settle.
/// An activation notification can arrive after the next shortcut has begun.
struct FocusCoordinator {
    private(set) var pending: FocusTarget?
    private var issued: FocusTarget?

    mutating func select(_ target: FocusTarget) {
        pending = target
    }

    mutating func takeTarget() -> FocusTarget? {
        guard let pending else { return nil }

        self.pending = nil
        issued = pending
        return pending
    }

    func shouldYield(to frontmost: pid_t?, navigating: Bool) -> Bool {
        guard pending != nil || navigating else { return false }
        guard let frontmost else { return true }

        return frontmost != issued?.pid && frontmost != pending?.pid
    }

    mutating func didScan() {
        issued = nil
    }
}

/// A timeout leaves the previous focus eligible for reuse. A successful
/// lookup with no focused window must clear it.
enum FocusSample {
    case unavailable
    case observed(CGWindowID?)

    mutating func read(_ lookup: () throws(AXTimeout) -> CGWindowID?) throws(AXTimeout) {
        self = try .observed(lookup())
    }

    func window(fallback: CGWindowID? = nil) -> CGWindowID? {
        switch self {
        case .unavailable: fallback
        case let .observed(id): id
        }
    }
}
