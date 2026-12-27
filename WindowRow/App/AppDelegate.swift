import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let manager = WindowManager()
    private var editor: NSWindow?
    private var settingsWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var accessCheck: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(activated), name: .windowFocusChanged, object: nil
        )
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(didUnhide(_:)),
            name: NSWorkspace.didUnhideApplicationNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(activated),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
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

    @objc private func didUnhide(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            manager.workspaces.didUnhide(app)
        }
    }

    @objc private func activated() {
        manager.refreshIfIdle()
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

    func editWorkspace(_ group: Workspace?) {
        if editor == nil {
            let view = WorkspaceEditor(manager: manager, group: group) { [weak self] in
                self?.editor?.close()
                self?.manager.update()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = group == nil ? "New Workspace" : "Edit Workspace"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            editor = window
        }
        NSApp.activate()
        editor?.makeKeyAndOrderFront(nil)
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
        if let window = notification.object as? NSWindow {
            if window === editor {
                editor = nil
                return
            }
            if window === settingsWindow {
                settingsWindow = nil
                return
            }
        }
        accessCheck?.cancel()
        accessCheck = nil
        setupWindow = nil
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.pause()
    }
}
