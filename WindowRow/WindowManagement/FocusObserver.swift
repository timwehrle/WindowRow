import ApplicationServices
import Foundation

extension Notification.Name {
    static let windowFocusChanged = Notification.Name("WindowRow.windowFocusChanged")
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
        let result = AXObserverCreate(pid, { _, _, _, _ in
            NotificationCenter.default.post(name: .windowFocusChanged, object: nil)
        }, &observer)
        guard result == .success, let observer else { return }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, nil) == .success
        else { return }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        current = (pid, observer)
    }
}
