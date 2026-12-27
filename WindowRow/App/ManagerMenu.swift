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
            let store = delegate.manager.workspaces
            Section("Workspaces") {
                Button("All Apps", systemImage: store.active == nil ? "checkmark" : "square.grid.2x2") {
                    store.select(nil)
                    delegate.manager.update()
                }
                ForEach(store.groups) { group in
                    Button(
                        group.name, systemImage: store.active?.id == group.id ? "checkmark" : "rectangle.stack"
                    ) {
                        store.select(group)
                        delegate.manager.update()
                    }
                }

                if let message = store.message {
                    Text(message)
                }
            }
            Button("New Workspace…") { delegate.editWorkspace(nil) }

            if !store.groups.isEmpty {
                Menu("Edit Workspace") {
                    ForEach(store.groups) { group in
                        Button(group.name) { delegate.editWorkspace(group) }
                    }
                }
            }
            Divider()
            Button("Previous Window") { delegate.manager.cycle(-1) }
            Button("Next Window") { delegate.manager.cycle(1) }

            if delegate.manager.scrollEnabled {
                Text("⌃⌥←  Previous    ⌃⌥→  Next")
                Text("Hold ⌥ and scroll to slide windows")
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
