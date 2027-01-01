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
    @ObservationIgnored private var trialExpiredWindow: NSWindow?
    @ObservationIgnored private var destructionCheck: Task<Void, Never>?
    @ObservationIgnored private var creationSettleCheck: Task<Void, Never>?
    @ObservationIgnored private var geometryCheck: Task<Void, Never>?
    @ObservationIgnored private var accessCheck: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if WINDOWROW_DISTRIBUTION
            let missingKeys = license.configuration.missingDistributionKeys
            precondition(
                missingKeys.isEmpty,
                "Missing required Polar Info.plist keys for distribution build: \(missingKeys.joined(separator: ", "))"
            )
        #endif

        manager.indicator.logo = WindowRowApp.logo
        manager.authorizeStart = { [weak self] in
            guard let self else { return true }

            if !license.allowsWindowManagement {
                showTrialExpired()
                return false
            }
            return true
        }

        license.onAccessLost = { [weak self] in
            guard let self else { return }

            manager.pause()
            showTrialExpired()
        }
        license.onAccessGranted = { [weak self] in
            guard let self else { return }

            trialExpiredWindow?.close()

            if manager.hasAccess, manager.state != .running {
                start()
            }
        }
        license.start()
        observeSystemEvents()

        if !license.allowsWindowManagement {
            showTrialExpired()
        } else if manager.hasAccess {
            start()
        } else {
            showSetup()
        }
    }

    private func observeSystemEvents() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowFocusChanged(_:)), name: .windowFocusChanged, object: nil)
        center.addObserver(self, selector: #selector(elementDestroyed), name: .elementDestroyed, object: nil)
        center.addObserver(self, selector: #selector(windowCreated), name: .windowCreated, object: nil)
        center.addObserver(self, selector: #selector(windowsChanged), name: .windowStructureChanged, object: nil)
        center.addObserver(self, selector: #selector(windowGeometryChanged), name: .windowGeometryChanged, object: nil)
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

    @objc private func elementDestroyed() {
        // App-wide notifications include non-window UI. Coalesce bursts and
        // let the inventory signature decide whether an AX scan is necessary.
        guard destructionCheck == nil else { return }

        destructionCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            self?.destructionCheck = nil
            self?.manager.checkInventory()
        }
    }

    @objc private func windowCreated() {
        manager.windowsChanged()

        // Newly created windows may not be onscreen yet or may restore their
        // own saved frame shortly after creation. Re-check once after settling.
        creationSettleCheck?.cancel()
        creationSettleCheck = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch { return }
            self?.creationSettleCheck = nil
            self?.manager.checkInventory()
        }
    }

    @objc private func windowGeometryChanged() {
        // Coalesce rapid app-driven moves/resizes and let the inventory signature
        // skip self-inflicted writes when frames already match the layout.
        guard geometryCheck == nil else { return }

        geometryCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.geometryCheck = nil
            self?.manager.checkInventory()
        }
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
        license.handleSystemWake()
        manager.desktopChanged()
    }

    func start() {
        guard manager.state != .starting, manager.state != .running else { return }
        guard license.allowsWindowManagement else {
            showTrialExpired()
            return
        }

        accessCheck?.cancel()
        Task {
            await manager.start()

            if manager.state == .running {
                setupWindow?.close()
                trialExpiredWindow?.close()
                license.recordAccessibilitySetupCompleted()
            } else if !license.allowsWindowManagement {
                showTrialExpired()
            } else {
                showSetup()
            }
        }
    }

    func showTrialExpired() {
        if trialExpiredWindow == nil {
            let view = TrialExpiredView(license: license) { [weak self] in
                guard let self else { return }

                trialExpiredWindow?.close()
                requestedSettingsTab = .license
                NSApp.activate()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.delegate = self
            window.title = "Window Row"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            trialExpiredWindow = window
        }

        NSApp.activate()
        trialExpiredWindow?.makeKeyAndOrderFront(nil)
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
        if let window = notification.object as? NSWindow, window === trialExpiredWindow {
            trialExpiredWindow = nil
            return
        }
        accessCheck?.cancel()
        accessCheck = nil
        setupWindow = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        manager.shutdown()
        Task {
            await manager.desktop.finishMotion(cancelled: true)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        license.stop()
        manager.shutdown()
    }
}
