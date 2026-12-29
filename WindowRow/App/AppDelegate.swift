import Observation
import SwiftUI

@MainActor
@Observable
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let manager = WindowManager()
    let license = LicenseController()
    var requestedSettingsTab: SettingsTab?
    #if WINDOWROW_DISTRIBUTION
        let updates = UpdateController()
    #endif

    @ObservationIgnored private var setupWindow: NSWindow?
    @ObservationIgnored private var accessCheck: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        manager.indicator.logo = WindowRowApp.logo
        observeSystemEvents()

        if manager.hasAccess {
            start()
        } else {
            showSetup()
        }
    }

    private func observeSystemEvents() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowFocusChanged(_:)), name: .windowFocusChanged, object: nil)
        center.addObserver(self, selector: #selector(windowsChanged), name: .windowStructureChanged, object: nil)
        center.addObserver(
            self, selector: #selector(refresh), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(applicationLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(applicationTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(windowsChanged), name: NSWorkspace.didHideApplicationNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(windowsChanged), name: NSWorkspace.didUnhideApplicationNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    @objc private func windowFocusChanged(_ notification: Notification) {
        let pid = (notification.object as? NSNumber)?.int32Value
        manager.focusChanged(pid: pid)
    }

    @objc private func applicationActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        manager.focusChanged(pid: app?.processIdentifier)
    }

    @objc private func windowsChanged() {
        manager.windowsChanged()
    }

    @objc private func applicationLaunched(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.activationPolicy == .regular
        {
            manager.applicationLaunched(app.processIdentifier)
        }
        manager.windowsChanged()
    }

    @objc private func applicationTerminated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            manager.applicationTerminated(app.processIdentifier)
        }
        manager.windowsChanged()
    }

    @objc private func spaceChanged() {
        manager.spaceChanged()
    }

    @objc private func refresh() {
        manager.desktopChanged()
    }

    func start() {
        guard manager.state != .starting, manager.state != .running else { return }

        accessCheck?.cancel()
        Task {
            await manager.start()

            if manager.state == .running {
                setupWindow?.close()
            } else {
                showSetup()
            }
        }
    }

    func showSetup() {
        if setupWindow == nil {
            let view = SetupView(manager: manager) { [weak self] in self?.start() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.delegate = self
            window.title = "Window Row"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            setupWindow = window
        }

        if manager.state == .setup {
            accessCheck?.cancel()
            accessCheck = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }

                    if manager.hasAccess {
                        start()
                        return
                    }
                    do {
                        try await Task.sleep(for: .milliseconds(500))
                    } catch {
                        return
                    }
                }
            }
        }
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        accessCheck?.cancel()
        accessCheck = nil
        setupWindow = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.shutdown()
    }
}
