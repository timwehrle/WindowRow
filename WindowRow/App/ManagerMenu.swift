import SwiftUI

struct ManagerMenu: View {
    let delegate: AppDelegate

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
            Button("Previous Window") { delegate.manager.cycle(-1) }
            Button("Next Window") { delegate.manager.cycle(1) }
            Divider()

            if delegate.manager.scrollEnabled {
                let shortcuts = delegate.manager.settings.shortcuts

                if let prev = shortcuts.previousWindow?.displayString,
                   let next = shortcuts.nextWindow?.displayString
                {
                    Text("\(prev)  Previous    \(next)  Next")
                }
                Text(
                    delegate.manager.settings.freeScrolling
                        ? "Hold ⌥ and scroll to pan freely"
                        : "Hold ⌥ and scroll to focus windows"
                )
            } else {
                Text("Shortcuts unavailable — check Accessibility and resume")
            }
            Button("Pause Window Row", action: delegate.manager.pause)
        case .paused:
            Text("Window Management Paused")
            Button("Resume Window Row", action: delegate.start)
        }
        Divider()
        Button("Settings…", action: delegate.showSettings)
            .keyboardShortcut(",")
        Button("About Window Row", action: showAboutPanel)
        Button("Quit Window Row", action: quit)
            .keyboardShortcut("q")
    }

    private func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
