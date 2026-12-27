import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let manager: WindowManager

    @State private var draft: Settings
    @State private var useFixedWidth: Bool
    @State private var fixedWidth: Int
    @State private var launchAtLogin: Bool
    @State private var errorMessage: String?

    init(manager: WindowManager) {
        self.manager = manager
        let current = manager.settings
        _draft = State(initialValue: current)
        _useFixedWidth = State(initialValue: current.columnWidth != nil)
        _fixedWidth = State(initialValue: current.columnWidth ?? 700)
        _launchAtLogin = State(initialValue: SMAppService.mainApp.status == .enabled)
    }

    var body: some View {
        Form {
            Section("Layout") {
                Picker("Column width", selection: $useFixedWidth) {
                    Text("Half screen (50%)").tag(false)
                    Text("Fixed").tag(true)
                }
                if useFixedWidth {
                    Stepper(value: $fixedWidth, in: 64 ... 65536, step: 20) {
                        HStack {
                            Text("Fixed width")
                            Spacer()
                            Text("\(fixedWidth) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Stepper(value: $draft.gap, in: 0 ... 1024, step: 2) {
                    HStack {
                        Text("Gap")
                        Spacer()
                        Text("\(draft.gap) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Stepper(value: $draft.padding, in: 0 ... 128, step: 2) {
                    HStack {
                        Text("Screen padding")
                        Spacer()
                        Text("\(draft.padding) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Focus Ring") {
                Picker("Style", selection: $draft.focus.style) {
                    Text("Border").tag(Settings.Focus.Style.border)
                    Text("Native").tag(Settings.Focus.Style.native)
                }
                .pickerStyle(.segmented)

                if draft.focus.style == .border {
                    LabeledContent("Width") {
                        HStack(spacing: 10) {
                            Slider(value: $draft.focus.width, in: 0.5 ... 6.0, step: 0.5)
                            Text("\(draft.focus.width.formatted(.number.precision(.fractionLength(0 ... 1)))) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                    LabeledContent("Corner radius") {
                        HStack(spacing: 10) {
                            Slider(value: $draft.focus.radius, in: 0 ... 64, step: 1)
                            Text("\(Int(draft.focus.radius.rounded())) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                    LabeledContent("Opacity") {
                        HStack(spacing: 10) {
                            Slider(value: $draft.focus.opacity, in: 0 ... 1, step: 0.05)
                            Text("\(Int((draft.focus.opacity * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                    Stepper(value: $draft.focus.duration, in: 0 ... 2000, step: 20) {
                        HStack {
                            Text("Fade duration")
                            Spacer()
                            Text("\(draft.focus.duration) ms")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                Stepper(value: $draft.interval, in: 50 ... 60000, step: 50) {
                    HStack {
                        Text("Poll interval")
                        Spacer()
                        Text("\(draft.interval) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Configuration File") {
                LabeledContent("Path") {
                    Text(displayPath)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Open Config File…", action: openConfigFile)
                    Spacer()
                    Button("Reset to Defaults", action: resetDefaults)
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
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: useFixedWidth) {
            draft.columnWidth = useFixedWidth ? fixedWidth : nil
        }
        .onChange(of: fixedWidth) {
            if useFixedWidth {
                draft.columnWidth = fixedWidth
            }
        }
        .onChange(of: draft) {
            saveDraft()
        }
        .onChange(of: launchAtLogin) {
            updateLaunchAtLogin()
        }
    }

    private var displayPath: String {
        let path = Settings.fileURL.path
        let home = URL.homeDirectory.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func saveDraft() {
        do {
            try manager.applySettings(draft)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openConfigFile() {
        let url = Settings.fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try draft.save(to: url)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        NSWorkspace.shared.open(url)
    }

    private func resetDefaults() {
        let defaults = Settings()
        useFixedWidth = defaults.columnWidth != nil
        fixedWidth = defaults.columnWidth ?? 700
        draft = defaults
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
