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
            Section("Startup") {
                Toggle("Launch at login", isOn: $launchAtLogin)
            }

            Section("Window Management") {
                Picker("Center focused window", selection: $draft.focusCentering) {
                    Text("Never").tag(Settings.FocusCentering.never)
                    Text("On overflow").tag(Settings.FocusCentering.onOverflow)
                    Text("Always").tag(Settings.FocusCentering.always)
                }
                .help("On overflow centers the new window when it and the previous window cannot fit together.")

                Toggle("Remember layout across restarts", isOn: $draft.rememberLayout)
                Toggle("Restore window positions on quit", isOn: $draft.restoreOnQuit)
            }

            Section("Advanced") {
                LabeledContent("Configuration file") {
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
            Text("This resets all preferences, including application rules, shortcuts, and advanced configuration.")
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
