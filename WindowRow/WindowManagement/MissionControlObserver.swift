import AppKit
import ApplicationServices
import CoreGraphics

private let dockBundleID = "com.apple.dock"
private let dockDidRestartNotification = Notification.Name("NSApplicationDockDidRestartNotification")

private let exposeShowAllWindows = "AXExposeShowAllWindows"
private let exposeShowFrontWindows = "AXExposeShowFrontWindows"
private let exposeShowDesktop = "AXExposeShowDesktop"
private let exposeExit = "AXExposeExit"

private let exposeNotifications = [
    exposeShowAllWindows,
    exposeShowFrontWindows,
    exposeShowDesktop,
    exposeExit
]

private func missionControlCallback(
    _: AXObserver,
    _: AXUIElement,
    notification: CFString,
    refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }

    let name = notification as String
    let observer = Unmanaged<MissionControlObserver>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        observer.handleNotification(name)
    }
}

@MainActor
final class MissionControlObserver {
    private weak static var current: MissionControlObserver?
    private var backdropCheck: Task<Void, Never>?
    private var needsCheck = false
    private var axObserver: AXObserver?
    private var dockElement: AXUIElement?
    private var dockRestartToken: NSObjectProtocol?
    private var onEnter: (@MainActor () -> Void)?
    private var onExit: (@MainActor () -> Void)?

    func start(onEnter: @escaping @MainActor () -> Void, onExit: @escaping @MainActor () -> Void) {
        guard self.onEnter == nil else { return }

        self.onEnter = onEnter
        self.onExit = onExit

        if #available(macOS 27, *) {
            Self.current = self
            observeSpaceWindows { _, _, _, _ in
                Task { @MainActor in MissionControlObserver.current?.checkBackdrop() }
            }
            return
        }

        dockRestartToken = NotificationCenter.default.addObserver(
            forName: dockDidRestartNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reattachToDock()
            }
        }
        attachToDock()
    }

    func stop() {
        if Self.current === self { Self.current = nil }
        backdropCheck?.cancel()
        backdropCheck = nil
        needsCheck = false

        if let token = dockRestartToken {
            NotificationCenter.default.removeObserver(token)
            dockRestartToken = nil
        }
        detachFromDock()
        onEnter = nil
        onExit = nil
    }

    fileprivate func handleNotification(_ name: String) {
        if name == exposeExit {
            onExit?()
        } else {
            onEnter?()
        }
    }

    private func reattachToDock() {
        detachFromDock()
        attachToDock()
    }

    private func attachToDock() {
        guard axObserver == nil,
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: dockBundleID)
                  .first?.processIdentifier
        else { return }

        var observer: AXObserver?
        guard AXObserverCreate(pid, missionControlCallback, &observer) == .success, let observer else { return }

        let element = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var registeredExit = false
        var registeredShowAll = false
        for name in exposeNotifications {
            let error = AXObserverAddNotification(observer, element, name as CFString, refcon)
            guard error == .success || error == .notificationAlreadyRegistered else { continue }

            if name == exposeExit { registeredExit = true }

            if name == exposeShowAllWindows { registeredShowAll = true }
        }

        guard registeredExit, registeredShowAll else {
            for name in exposeNotifications {
                AXObserverRemoveNotification(observer, element, name as CFString)
            }
            return
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer
        dockElement = element
    }

    private func detachFromDock() {
        guard let observer = axObserver, let element = dockElement else { return }

        for name in exposeNotifications {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
        CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer))
        axObserver = nil
        dockElement = nil
    }

    /// A single transition can add and remove many windows. Coalesce each burst
    /// and repeat only if another event arrived while reading WindowServer.
    private func checkBackdrop() {
        needsCheck = true
        guard backdropCheck == nil else { return }

        backdropCheck = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }

            while needsCheck {
                needsCheck = false
                let screens = NSScreen.displayAreas(padding: 0, gap: 0)
                let visible = await Task.detached(priority: .userInitiated) {
                    Self.isOverlayVisible(on: screens)
                }.value
                guard !Task.isCancelled else { return }
                guard let visible else { continue }

                if visible { onEnter?() } else { onExit?() }
            }
            backdropCheck = nil
        }
    }

    /// An unavailable snapshot is not evidence that Mission Control closed.
    nonisolated static func isOverlayVisible(on screens: [CGDirectDisplayID: DisplayArea]) -> Bool? {
        guard !screens.isEmpty, let snapshot = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }

        if #available(macOS 27, *) {
            return snapshot.contains { isBackdrop($0, on: screens) }
        }

        // Older systems enter through Dock AX notifications. Only use the
        // Dock overlay for exit recovery since Cmd-Tab also shows one.
        let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
        return snapshot.contains { info in
            info[kCGWindowLayer as String] as? Int == dockLayer &&
                info[kCGWindowOwnerName as String] as? String == "Dock" &&
                coversDisplay(info, on: screens)
        }
    }

    nonisolated static func isBackdrop(_ info: [String: Any], on screens: [CGDirectDisplayID: DisplayArea]) -> Bool {
        info[kCGWindowLayer as String] as? Int == 19 &&
            info[kCGWindowOwnerName as String] as? String == "WindowManager" &&
            info[kCGWindowIsOnscreen as String] as? Bool == true &&
            coversDisplay(info, on: screens)
    }

    private nonisolated static func coversDisplay(
        _ info: [String: Any], on screens: [CGDirectDisplayID: DisplayArea]
    ) -> Bool {
        guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return false }

        return screens.values.contains { $0.bounds == frame }
    }
}
