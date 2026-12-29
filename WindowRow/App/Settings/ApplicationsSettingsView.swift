import SwiftUI

struct ApplicationsSettingsView: View {
    @Binding var rules: [String: Settings.ApplicationRule]
    @State private var applications: [String: String] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(applications.keys.sorted(by: byName), id: \.self) { id in
                    Picker(selection: $rules[id]) {
                        Text("Automatic").tag(nil as Settings.ApplicationRule?)
                        Text("Always Float").tag(Settings.ApplicationRule.float as Settings.ApplicationRule?)
                        Text("Always Tile").tag(Settings.ApplicationRule.tile as Settings.ApplicationRule?)
                    } label: {
                        Text(applications[id] ?? id)
                        Text(id)
                    }
                }
            } header: {
                Text("Running and configured applications")
            } footer: {
                Text("""
                Automatic floats windows that enforce an aspect ratio or reject the column height. \
                Dialogs and fixed-size windows stay outside the layout.
                """)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadApplications)
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                loadApplications()
            }
        }
    }

    private func byName(_ first: String, _ second: String) -> Bool {
        (applications[first] ?? first).localizedStandardCompare(applications[second] ?? second) == .orderedAscending
    }

    private func loadApplications() {
        var names: [String: String] = [:]
        for id in rules.keys {
            names[id] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?
                .deletingPathExtension().lastPathComponent ?? id
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard app.processIdentifier != getpid(), let id = app.bundleIdentifier,
                  Settings.validBundleID(id) else { continue }

            names[id] = app.localizedName ?? id
        }
        applications = names
    }
}
