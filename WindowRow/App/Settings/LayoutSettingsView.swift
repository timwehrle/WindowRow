import SwiftUI

struct LayoutSettingsView: View {
    @Binding var draft: Settings

    var body: some View {
        Form {
            Section("Columns") {
                LayoutPreview(settings: draft)
                Picker("Default width", selection: $draft.columnWidth) {
                    if case let .fixed(points) = draft.columnWidth {
                        Text("\(points) pt (from config)").tag(Settings.ColumnWidth.fixed(points))
                    }
                    ForEach(percentages, id: \.self) { percent in
                        Text("\(percent)%").tag(Settings.ColumnWidth.preset(percent))
                    }
                }
                Toggle(isOn: $draft.fillSingleWindow) {
                    Text("Expand single window")
                    Text("Fill the available space when only one tiled window is open.")
                }
                PreferredWidthsField(widths: $draft.preferredWidths)
            }

            Section("Spacing") {
                StepperRow(
                    title: "Gap between windows",
                    valueText: "\(draft.gap) pt",
                    value: $draft.gap,
                    range: 0 ... 1024,
                    step: 2
                )
                StepperRow(
                    title: "Screen padding",
                    valueText: "\(draft.padding) pt",
                    value: $draft.padding,
                    range: 0 ... 128,
                    step: 2
                )
            }

            Section {
                Picker("Scroll modifier", selection: $draft.scrollModifier) {
                    ForEach(ScrollModifier.allCases) { modifier in
                        Text(modifier.title).tag(modifier)
                    }
                }

                if draft.scrollModifier != .none {
                    Toggle("Free scrolling", isOn: $draft.freeScrolling)
                }
            } header: {
                Text("Scrolling")
            } footer: {
                if draft.scrollModifier != .none {
                    Text(scrollFooter)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var percentages: [Int] {
        var choices = Set(draft.preferredWidths + [25, 33, 50, 66, 75, 100])

        if case let .preset(percent) = draft.columnWidth { choices.insert(percent) }
        return choices.sorted()
    }

    private var scrollFooter: String {
        let modifier = draft.scrollModifier.shortName
        return draft.freeScrolling
            ? "Hold \(modifier) and scroll to pan freely across windows."
            : "Hold \(modifier) and scroll to focus one window at a time."
    }
}
