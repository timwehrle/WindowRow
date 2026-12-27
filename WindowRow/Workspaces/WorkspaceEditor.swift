import SwiftUI

struct WorkspaceEditor: View {
    let manager: WindowManager
    private var store: WorkspaceStore { manager.workspaces }
    let original: Workspace?
    let close: () -> Void
    private let choices: [String]
    @State private var draft: Workspace
    @State private var confirmingDelete = false
    @FocusState private var naming: Bool

    init(manager: WindowManager, group: Workspace?, close: @escaping () -> Void) {
        self.manager = manager
        original = group
        self.close = close
        _draft = State(initialValue: group ?? Workspace())
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap(\.bundleIdentifier)
        choices = Set(running + (group?.apps ?? [])).sorted {
            Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending
        }
    }

    private static func name(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?
            .deletingPathExtension().lastPathComponent ?? id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Workspace name", text: $draft.name, prompt: Text("Review"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($naming)
                .onAppear { naming = true }
            Text("Choose apps to show together. Switching hides other managed apps across all Spaces.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(choices, id: \.self) { id in
                Toggle(isOn: membership(id)) {
                    HStack {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                        }
                        Text(Self.name(id))
                    }
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.bordered)
            .frame(height: 236)

            if !draft.name.isEmpty, !draft.apps.isEmpty, draft.validated(among: store.groups) == nil {
                Text("Use a unique name of up to 30 characters. All Apps is reserved.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if let original {
                    Button("Delete…", role: .destructive) { confirmingDelete = true }
                        .confirmationDialog("Delete this workspace?", isPresented: $confirmingDelete) {
                            Button("Delete Workspace", role: .destructive) {
                                store.delete(original)
                                close()
                            }
                        }
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(manager.state == .running ? "Save and Switch" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validated(among: store.groups) == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func membership(_ id: String) -> Binding<Bool> {
        Binding(
            get: { draft.apps.contains(id) },
            set: { selected in
                draft.apps.removeAll { $0 == id }

                if selected {
                    draft.apps.append(id)
                }
            }
        )
    }

    private func save() {
        guard let group = draft.validated(among: store.groups) else { return }

        store.save(group)

        if manager.state == .running {
            store.select(group)
        }
        close()
    }
}
