import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

private extension Settings.Focus {
    var selectedColor: Color {
        get { Color(nsColor: borderColor) }
        set { setColor(NSColor(newValue)) }
    }

    var matchesWindow: Bool {
        get { radius == nil }
        set { radius = newValue ? nil : FocusRing.fallbackRadius }
    }

    var customRadius: Double {
        get { radius ?? FocusRing.fallbackRadius }
        set { radius = newValue }
    }
}

struct SettingsView: View {
    let manager: WindowManager

    private typealias ShortcutPath = WritableKeyPath<Settings.Shortcuts, Shortcut?>
    @State private var recording: ShortcutPath?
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
            layoutSection
            focusSection
            shortcutsSection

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
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .frame(width: 460, height: 640)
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

    private var focusSection: some View {
        Section("Focus Ring") {
            Picker("Style", selection: $draft.focus.style) {
                Text("Border").tag(Settings.Focus.Style.border)
                Text("Native").tag(Settings.Focus.Style.native)
            }
            .pickerStyle(.segmented)

            if draft.focus.style == .border {
                HStack {
                    ColorPicker("Color", selection: $draft.focus.selectedColor, supportsOpacity: false)
                    Button("Use Accent") { draft.focus.color = nil }
                        .disabled(draft.focus.color == nil)
                }
                LabeledContent("Width") {
                    HStack(spacing: 10) {
                        Slider(value: $draft.focus.width, in: 0.5 ... 6.0, step: 0.5)
                        Text("\(draft.focus.width.formatted(.number.precision(.fractionLength(0 ... 1)))) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                cornerControls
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
    }

    @ViewBuilder
    private var cornerControls: some View {
        Toggle("Match window corners", isOn: $draft.focus.matchesWindow)
        if !draft.focus.matchesWindow {
            LabeledContent("Corner radius") {
                HStack(spacing: 10) {
                    Slider(value: $draft.focus.customRadius, in: 0 ... 64, step: 1)
                    Text("\(Int(draft.focus.customRadius.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }

    private var layoutSection: some View {
        Section {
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
            PreferredWidthsField(widths: $draft.preferredWidths)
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
            Toggle("Free scrolling", isOn: $draft.freeScrolling)
        } header: {
            Text("Layout")
        } footer: {
            Text(
                draft.freeScrolling
                    ? "Hold Option and scroll to pan freely across windows."
                    : "Hold Option and scroll to focus one window at a time."
            )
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
        stopRecording()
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

    private var shortcutsSection: some View {
        Section("Shortcuts") {
            shortcutRow("Previous window", \.previousWindow)
            shortcutRow("Next window", \.nextWindow)
            shortcutRow("Increase width", \.increaseWidth)
            shortcutRow("Decrease width", \.decreaseWidth)
            Text("Include Control, Option or Command.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func shortcutRow(_ title: String, _ path: ShortcutPath) -> some View {
        let shortcut = draft.shortcuts[keyPath: path]
        let active = recording == path
        return LabeledContent(title) {
            HStack(spacing: 6) {
                Button(active ? "Type shortcut…" : shortcut?.displayString ?? "None") {
                    stopRecording()

                    if !active { startRecording(path) }
                }
                .font(.callout.monospaced())
                .buttonStyle(.bordered)
                .tint(active ? .accentColor : nil)
                .accessibilityLabel("Record \(title) shortcut")

                if shortcut != nil, !active {
                    Button {
                        stopRecording()
                        draft.shortcuts[keyPath: path] = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear shortcut")
                    .accessibilityLabel("Clear \(title) shortcut")
                }
            }
        }
    }

    private func startRecording(_ path: ShortcutPath) {
        recording = path
        WindowInput.recordShortcut { event in
            guard event.keyCode != kVK_Escape else {
                stopRecording()
                return
            }
            guard let flags = event.cgEvent?.flags else { return }
            guard let shortcut = Shortcut(keyCode: Int(event.keyCode), modifiers: flags) else {
                NSSound.beep()
                return
            }

            var shortcuts = draft.shortcuts
            shortcuts[keyPath: path] = shortcut
            guard !shortcuts.hasDuplicates else {
                NSSound.beep()
                return
            }

            draft.shortcuts = shortcuts
            stopRecording()
        }
    }

    private func stopRecording() {
        guard recording != nil else { return }

        WindowInput.stopRecording()
        recording = nil
    }
}

private struct PreferredWidthsField: View {
    @Binding var widths: [Int]
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Preferred widths (%)", text: $text)
                .focused($editing)
                .onSubmit { save() }
                .onChange(of: editing) {
                    if !editing { save() }
                }
                .onChange(of: widths, initial: true) {
                    text = widths.map(String.init).joined(separator: ", ")
                }
                .onDisappear { save() }

            if Settings.parseWidths(text) == nil {
                Text("Enter unique percentages from 1 to 100, separated by commas.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func save() {
        guard let parsed = Settings.parseWidths(text) else { return }

        widths = parsed
        text = parsed.map(String.init).joined(separator: ", ")
    }
}
