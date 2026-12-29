import SwiftUI

struct LayoutSettingsView: View {
    @Binding var draft: Settings

    @State private var useFixedWidth = false
    @State private var fixedWidth = 700

    var body: some View {
        Form {
            columns

            Section("Spacing") {
                LabeledContent("Gap between windows") {
                    HStack(spacing: 8) {
                        Text("\(draft.gap) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Gap", value: $draft.gap, in: 0 ... 1024, step: 2)
                            .labelsHidden()
                    }
                }

                LabeledContent("Screen padding") {
                    HStack(spacing: 8) {
                        Text("\(draft.padding) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("Screen padding", value: $draft.padding, in: 0 ... 128, step: 2)
                            .labelsHidden()
                    }
                }
            }

            Section {
                Toggle("Free scrolling", isOn: $draft.freeScrolling)
            } header: {
                Text("Scrolling Behavior")
            } footer: {
                Text(scrollFooter)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: syncFromDraft)
        .onChange(of: draft.columnWidth) {
            syncFromDraft()
        }
        .onChange(of: useFixedWidth) {
            draft.columnWidth = useFixedWidth ? clampedFixedWidth : nil
        }
        .onChange(of: fixedWidth) {
            if useFixedWidth {
                draft.columnWidth = clampedFixedWidth
            }
        }
    }

    private var columns: some View {
        Section("Columns") {
            Picker("Default width", selection: $useFixedWidth) {
                Text("Half screen (50%)").tag(false)
                Text("Fixed").tag(true)
            }

            if useFixedWidth {
                LabeledContent("Fixed width") {
                    HStack(spacing: 8) {
                        TextField("Width", value: $fixedWidth, format: .number)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 68)
                        Text("pt")
                            .foregroundStyle(.secondary)
                        Stepper("Fixed width", value: $fixedWidth, in: 64 ... 65536, step: 20)
                            .labelsHidden()
                    }
                }
            }

            Toggle(isOn: $draft.fillSingleWindow) {
                Text("Expand single window")
                Text("Automatically fill the available space when only one tiled window is open.")
            }

            PreferredWidthsField(widths: $draft.preferredWidths)
        }
    }

    private var clampedFixedWidth: Int {
        min(65536, max(64, fixedWidth))
    }

    private var scrollFooter: String {
        if draft.scrollModifier == .none {
            return "Scroll modifier is disabled in General settings."
        }
        let modifier = draft.scrollModifier.shortName
        return draft.freeScrolling
            ? "Hold \(modifier) and scroll to pan freely across windows."
            : "Hold \(modifier) and scroll to focus one window at a time."
    }

    private func syncFromDraft() {
        let isFixed = draft.columnWidth != nil

        if useFixedWidth != isFixed {
            useFixedWidth = isFixed
        }

        if let width = draft.columnWidth, fixedWidth != width {
            fixedWidth = width
        }
    }
}
