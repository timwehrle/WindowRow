import SwiftUI

struct FocusSettingsView: View {
    @Binding var focus: Settings.Focus

    var body: some View {
        Form {
            Section {
                FocusRingPreview(focus: focus)
            }

            Section("Focus Ring") {
                Picker("Style", selection: $focus.style) {
                    Text("Border").tag(Settings.Focus.Style.border)
                    Text("Native").tag(Settings.Focus.Style.native)
                }
                .pickerStyle(.segmented)

                if focus.style == .border {
                    FocusBorderControlsView(focus: $focus)
                }
            }
        }
        .formStyle(.grouped)
    }
}
