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

struct FocusBorderControlsView: View {
    @Binding var focus: Settings.Focus

    var body: some View {
        HStack {
            ColorPicker("Color", selection: $focus.selectedColor, supportsOpacity: false)
            Button("Use Accent", action: useAccentColor)
                .disabled(focus.color == nil)
        }

        LabeledContent("Width") {
            HStack(spacing: 10) {
                Slider(value: $focus.width, in: 0.5 ... 6.0, step: 0.5)
                Text("\(focus.width.formatted(.number.precision(.fractionLength(0 ... 1)))) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        }

        Toggle("Match window corners", isOn: $focus.matchesWindow)

        if !focus.matchesWindow {
            LabeledContent("Corner radius") {
                HStack(spacing: 10) {
                    Slider(value: $focus.customRadius, in: 0 ... 64, step: 1)
                    Text("\(Int(focus.customRadius.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }

        LabeledContent("Opacity") {
            HStack(spacing: 10) {
                Slider(value: $focus.opacity, in: 0 ... 1, step: 0.05)
                Text(focus.opacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        }

        LabeledContent("Fade duration") {
            HStack(spacing: 8) {
                Text("\(focus.duration) ms")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("Fade duration", value: $focus.duration, in: 0 ... 2000, step: 20)
                    .labelsHidden()
            }
        }
    }

    private func useAccentColor() {
        focus.color = nil
    }
}
