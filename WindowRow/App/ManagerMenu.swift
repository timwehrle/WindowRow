import SwiftUI

struct ManagerMenu: View {
    let delegate: AppDelegate
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        switch delegate.manager.state {
        case .setup:
            Button("Set Up Window Row…", action: delegate.showSetup)
        case .failed:
            Button("Review Startup Error…", action: delegate.showSetup)
        case .starting:
            Text("Starting Window Row…")
        case .running:
            if let spaceLabel = delegate.manager.indicator.space?.label {
                Text(spaceLabel)
                Divider()
            }

            if !delegate.manager.scrollEnabled {
                Text("Shortcuts unavailable — check Accessibility and resume")
            }
            Button("Pause Window Row", action: delegate.manager.pause)
        case .paused:
            Text("Window Management Paused")
            Button("Resume Window Row", action: delegate.start)
        }
        Divider()
        Button("Settings…", action: showSettings)
            .keyboardShortcut(",")
        #if WINDOWROW_DISTRIBUTION
            UpdateButton(updates: delegate.updates)
        #endif
        Button("About Window Row", action: showAboutPanel)
        Button("Quit Window Row", action: quit)
            .keyboardShortcut("q")
    }

    private func showSettings() {
        NSApp.activate()
        openSettings()
    }

    private func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
