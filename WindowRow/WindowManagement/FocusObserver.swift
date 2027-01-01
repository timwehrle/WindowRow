import ApplicationServices
import Foundation

extension Notification.Name {
    static let windowFocusChanged = Notification.Name("WindowRow.windowFocusChanged")
    static let elementDestroyed = Notification.Name("WindowRow.elementDestroyed")
    static let windowCreated = Notification.Name("WindowRow.windowCreated")
    static let windowStructureChanged = Notification.Name("WindowRow.windowStructureChanged")
    static let windowGeometryChanged = Notification.Name("WindowRow.windowGeometryChanged")
}

/// Maintains persistent AX observers for running regular applications so focus
/// and window lifecycle changes arrive without polling or re-attachment races.
actor FocusObserver {
    private struct Entry {
        let observer: AXObserver
        var pending: [String]
        var attached = false
    }

    private static let notifications: [String] = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXMovedNotification,
        kAXResizedNotification
    ]

    private static let retryDelaysMilliseconds = [100, 300, 1000]

    private var entries: [pid_t: Entry] = [:]
    private var retries: [pid_t: Task<Void, Never>] = [:]

    func observeAll(_ pids: [pid_t]) {
        for pid in pids {
            observe(pid)
        }
    }

    func observe(_ pid: pid_t?) {
        guard let pid, pid != getpid() else { return }

        if let existing = entries[pid], existing.pending.isEmpty { return }

        let complete = attach(pid)

        if complete {
            retries.removeValue(forKey: pid)?.cancel()
        } else if retries[pid] == nil {
            scheduleRetries(for: pid)
        }
    }

    private func attach(_ pid: pid_t) -> Bool {
        var entry: Entry

        if let existing = entries[pid] {
            entry = existing
        } else {
            var created: AXObserver?
            let result = AXObserverCreate(pid, { _, element, notification, _ in
                var source: pid_t = 0
                AXUIElementGetPid(element, &source)
                let name: Notification.Name = switch notification as String {
                case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
                    .windowFocusChanged
                case kAXUIElementDestroyedNotification:
                    .elementDestroyed
                case kAXWindowCreatedNotification:
                    .windowCreated
                case kAXMovedNotification, kAXResizedNotification:
                    .windowGeometryChanged
                default:
                    .windowStructureChanged
                }
                NotificationCenter.default.post(name: name, object: source == 0 ? nil : NSNumber(value: source))
            }, &created)
            guard result == .success, let created else { return false }

            entry = Entry(observer: created, pending: Self.notifications)
        }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var remaining: [String] = []
        var registeredAny = entry.attached
        for notification in entry.pending {
            switch AXObserverAddNotification(entry.observer, app, notification as CFString, nil) {
            case .notificationAlreadyRegistered, .success:
                registeredAny = true
            case .actionUnsupported, .attributeUnsupported, .notificationUnsupported:
                break
            default:
                remaining.append(notification)
            }
        }
        guard registeredAny else { return false }

        if !entry.attached {
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
            entry.attached = true
        }
        entry.pending = remaining
        entries[pid] = entry
        return remaining.isEmpty
    }

    private func scheduleRetries(for pid: pid_t) {
        retries[pid] = Task { [weak self] in
            for delay in Self.retryDelaysMilliseconds {
                do {
                    try await Task.sleep(for: .milliseconds(delay))
                } catch { return }
                guard let self, !Task.isCancelled else { return }

                if await attach(pid) {
                    await clearRetry(pid)
                    return
                }
            }
            await self?.clearRetry(pid)
        }
    }

    private func clearRetry(_ pid: pid_t) {
        retries.removeValue(forKey: pid)
    }

    func remove(_ pid: pid_t) {
        retries.removeValue(forKey: pid)?.cancel()
        guard let entry = entries.removeValue(forKey: pid), entry.attached else { return }

        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
    }

    func stopAll() {
        for task in retries.values {
            task.cancel()
        }
        retries.removeAll()
        for entry in entries.values where entry.attached {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        }
        entries.removeAll()
    }
}

/// Only the latest selection is raised once the input queue drains.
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

    func expectsActivation(of pid: pid_t) -> Bool {
        issued?.pid == pid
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

    mutating func read(_ lookup: () throws(AXTimeout) -> CGWindowID?) {
        do {
            self = try .observed(lookup())
        } catch {
            // Focus is optional. Keep the process's geometry usable during activation.
            self = .unavailable
        }
    }

    func window(fallback: CGWindowID? = nil) -> CGWindowID? {
        switch self {
        case .unavailable: fallback
        case let .observed(id): id
        }
    }
}
