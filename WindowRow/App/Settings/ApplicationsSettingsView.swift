import SwiftUI
import UniformTypeIdentifiers

struct ApplicationsSettingsView: View {
    private struct Application: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
    }

    @Binding var rules: [String: Settings.ApplicationRule]
    @State private var applications: [Application] = []
    @State private var choosingApplication = false
    @State private var selected: Application?
    @State private var choosingRule = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Button("Add Application…", systemImage: "plus") {
                    choosingApplication = true
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                ForEach(applications) { app in
                    Picker(selection: $rules[app.id]) {
                        Text("Automatic").tag(nil as Settings.ApplicationRule?)
                        Text("Always Float").tag(Settings.ApplicationRule.float as Settings.ApplicationRule?)
                        Text("Always Tile").tag(Settings.ApplicationRule.tile as Settings.ApplicationRule?)
                    } label: {
                        applicationLabel(app)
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
        .fileImporter(
            isPresented: $choosingApplication,
            allowedContentTypes: [.applicationBundle],
            onCompletion: select
        )
        .confirmationDialog(
            "How should Window Row handle \(selected?.name ?? "this app")?",
            isPresented: $choosingRule, titleVisibility: .visible, presenting: selected
        ) { app in
            Button("Always Float") { rules[app.id] = .float }
            Button("Always Tile") { rules[app.id] = .tile }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear(perform: loadApplications)
        .onChange(of: rules) { loadApplications() }
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                loadApplications()
            }
        }
    }

    private func applicationLabel(_ app: Application) -> some View {
        HStack {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading) {
                Text(app.name)

                if app.name != app.id, applications.contains(where: { $0.id != app.id && $0.name == app.name }) {
                    Text(app.id).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func select(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            guard let id = Bundle(url: url)?.bundleIdentifier, Settings.validBundleID(id),
                  id != Bundle.main.bundleIdentifier
            else {
                errorMessage = "Choose another application with a valid bundle identifier."
                return
            }

            errorMessage = nil
            selected = Application(id: id, name: url.deletingPathExtension().lastPathComponent, icon: nil)
            choosingRule = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadApplications() {
        var entries: [String: Application] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard app.processIdentifier != getpid(), let id = app.bundleIdentifier,
                  Settings.validBundleID(id) else { continue }

            entries[id] = Application(id: id, name: app.localizedName ?? id, icon: app.icon)
        }
        for id in rules.keys where entries[id] == nil {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            entries[id] = Application(
                id: id, name: url?.deletingPathExtension().lastPathComponent ?? id,
                icon: url.map { NSWorkspace.shared.icon(forFile: $0.path(percentEncoded: false)) }
            )
        }
        applications = entries.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
