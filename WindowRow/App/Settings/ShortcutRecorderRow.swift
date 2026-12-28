import SwiftUI

struct ShortcutRecorderRow: View {
    let title: String
    let shortcut: Shortcut?
    let isRecording: Bool
    let onToggleRecord: () -> Void
    let onClear: () -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button(action: onToggleRecord) {
                    Text(isRecording ? "Type shortcut…" : shortcut?.displayString ?? "None")
                        .font(.callout.monospaced())
                        .foregroundStyle(shortcut == nil && !isRecording ? .secondary : .primary)
                        .frame(minWidth: 96)
                }
                .buttonStyle(.bordered)
                .tint(isRecording ? .accentColor : nil)
                .accessibilityLabel("Record \(title) shortcut")

                if shortcut != nil, !isRecording {
                    Button("Clear \(title) shortcut", systemImage: "xmark.circle.fill", action: onClear)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear shortcut")
                }
            }
        }
    }
}
