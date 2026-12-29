import Carbon.HIToolbox
import SwiftUI

struct ShortcutsSettingsView: View {
    @Binding var shortcuts: Settings.Shortcuts
    let input: any WindowInputManaging

    @State private var recording: ShortcutAction?
    @State private var conflict: ShortcutConflict?

    private struct ShortcutConflict {
        let target: ShortcutAction
        let existing: ShortcutAction
        let shortcut: Shortcut
    }

    var body: some View {
        Form {
            if let conflict {
                Section {
                    HStack(spacing: 10) {
                        Label(
                            "\(conflict.shortcut.displayString) is already used by \(conflict.existing.title).",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                        Spacer()
                        Button("Replace", action: replaceConflict)
                        Button("Cancel", action: clearConflict)
                    }
                }
            }

            ForEach(ShortcutAction.Category.allCases) { category in
                Section(category.rawValue) {
                    ForEach(category.actions) { action in
                        ShortcutRecorderRow(
                            title: action.title,
                            shortcut: shortcuts[action],
                            isRecording: recording == action,
                            onToggleRecord: { toggleRecording(action) },
                            onClear: { clearShortcut(action) }
                        )
                    }
                }
            }

            Section {
                HStack {
                    Text("Include Control, Option, or Command. Press Escape to cancel.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Shortcuts", action: resetShortcuts)
                        .disabled(shortcuts == Settings.Shortcuts())
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: stopRecording)
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSWindow.didResignKeyNotification) {
                stopRecording()
            }
        }
    }

    private func toggleRecording(_ action: ShortcutAction) {
        let wasRecording = recording == action
        stopRecording()
        conflict = nil

        if !wasRecording {
            startRecording(action)
        }
    }

    private func clearShortcut(_ action: ShortcutAction) {
        stopRecording()
        conflict = nil
        shortcuts[action] = nil
    }

    private func resetShortcuts() {
        stopRecording()
        conflict = nil
        shortcuts = Settings.Shortcuts()
    }

    private func replaceConflict() {
        guard let conflict else { return }

        shortcuts[conflict.existing] = nil
        shortcuts[conflict.target] = conflict.shortcut
        self.conflict = nil
    }

    private func clearConflict() {
        conflict = nil
    }

    private func startRecording(_ action: ShortcutAction) {
        recording = action
        input.recordShortcut { event in
            guard event.keyCode != kVK_Escape else {
                stopRecording()
                return
            }
            guard let flags = event.cgEvent?.flags else { return }
            guard let shortcut = Shortcut(keyCode: Int(event.keyCode), modifiers: flags) else {
                NSSound.beep()
                return
            }

            if let existing = shortcuts.conflictingAction(for: shortcut, excluding: action) {
                conflict = ShortcutConflict(target: action, existing: existing, shortcut: shortcut)
                stopRecording()
                return
            }

            shortcuts[action] = shortcut
            conflict = nil
            stopRecording()
        }
    }

    private func stopRecording() {
        guard recording != nil else { return }

        input.stopRecording()
        recording = nil
    }
}
