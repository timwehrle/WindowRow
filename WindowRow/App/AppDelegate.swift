import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let manager = WindowManager()
    private var settingsWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var accessCheck: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(activated), name: .windowFocusChanged, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowsChanged), name: .windowStructureChanged, object: nil
        )
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(activated),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(windowsChanged),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(refresh),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        if manager.hasAccess {
            start()
        } else {
            showSetup()
        }
    }

    @objc private func activated() {
        manager.focusChanged()
    }

    @objc private func windowsChanged() {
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

    func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(manager: manager)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Window Row Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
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
        if let window = notification.object as? NSWindow, window === settingsWindow {
            settingsWindow = nil
            return
        }
        accessCheck?.cancel()
        accessCheck = nil
        setupWindow = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.pause()
    }
}
