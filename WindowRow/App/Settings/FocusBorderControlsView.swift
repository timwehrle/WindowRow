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

        SliderRow(
            title: "Width",
            valueText: "\(focus.width.formatted(.number.precision(.fractionLength(0 ... 1)))) pt",
            value: $focus.width,
            range: 0.5 ... 6.0,
            step: 0.5
        )

        Toggle("Match window corners", isOn: $focus.matchesWindow)

        if !focus.matchesWindow {
            SliderRow(
                title: "Corner radius",
                valueText: "\(Int(focus.customRadius.rounded())) pt",
                value: $focus.customRadius,
                range: 0 ... 64,
                step: 1
            )
        }

        SliderRow(
            title: "Opacity",
            valueText: focus.opacity.formatted(.percent.precision(.fractionLength(0))),
            value: $focus.opacity,
            range: 0 ... 1,
            step: 0.05
        )

        StepperRow(
            title: "Fade duration",
            valueText: "\(focus.duration) ms",
            value: $focus.duration,
            range: 0 ... 2000,
            step: 20
        )
    }

    private func useAccentColor() {
        focus.color = nil
    }
}
