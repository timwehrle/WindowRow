import ServiceManagement
import SwiftUI

struct GeneralSettingsView: View {
    @Binding var draft: Settings
    @Binding var errorMessage: String?
    let onResetDefaults: () -> Void

    @State private var launchAtLogin = false
    @State private var loadedLaunchAtLogin = false
    @State private var confirmingReset = false

    var body: some View {
        Form {
            Section("Startup & Polling") {
                Toggle("Launch at login", isOn: $launchAtLogin)

                LabeledContent("Poll interval") {
                    HStack(spacing: 8) {
                        Text("\(draft.interval) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Poll interval", value: $draft.interval, in: 50 ... 60000, step: 50)
                            .labelsHidden()
                    }
                }
            }

            Section("Scrolling") {
                Picker("Scroll modifier", selection: $draft.scrollModifier) {
                    ForEach(ScrollModifier.allCases) { modifier in
                        Text(modifier.title).tag(modifier)
                    }
                }
            }

            Section("Configuration File") {
                LabeledContent("Path") {
                    Text(displayPath)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack {
                    Button("Open Config…", action: openConfigFile)
                    Button("Reveal in Finder", action: revealConfigFile)
                    Spacer()
                    Button("Reset to Defaults…", role: .destructive, action: requestReset)
                        .disabled(draft == Settings())
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loadedLaunchAtLogin = true
        }
        .onChange(of: launchAtLogin) {
            if loadedLaunchAtLogin {
                updateLaunchAtLogin()
            }
        }
        .confirmationDialog(
            "Reset all settings to defaults?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset to Defaults", role: .destructive, action: onResetDefaults)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This resets layout, focus ring, scroll modifier, and all custom shortcuts.")
        }
    }

    private var displayPath: String {
        let path = Settings.fileURL.path(percentEncoded: false)
        let home = URL.homeDirectory.path(percentEncoded: false)

        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func requestReset() {
        confirmingReset = true
    }

    private func ensureConfigFileExists() -> URL? {
        let url = Settings.fileURL

        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            do {
                try draft.save(to: url)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
                return nil
            }
        }
        return url
    }

    private func openConfigFile() {
        guard let url = ensureConfigFileExists() else { return }

        NSWorkspace.shared.open(url)
    }

    private func revealConfigFile() {
        guard let url = ensureConfigFileExists() else { return }

        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func updateLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
