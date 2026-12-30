import SwiftUI

struct PreferredWidthsField: View {
    @Binding var widths: [Int]
    @State private var newPercent = ""
    @State private var showInvalidHint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Width presets") {
                HStack(spacing: 6) {
                    TextField("Add percentage", text: $newPercent, prompt: Text("e.g. 75"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 68)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .onSubmit(addWidth)
                    Text("%")
                        .foregroundStyle(.secondary)
                    Button("Add preset", systemImage: "plus", action: addWidth)
                        .labelStyle(.iconOnly)
                        .controlSize(.small)
                        .disabled(parsedCandidate == nil)
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 72), spacing: 6, alignment: .leading)],
                alignment: .leading, spacing: 6
            ) {
                ForEach(widths, id: \.self) { percent in
                    HStack(spacing: 4) {
                        Text("\(percent)%")
                            .font(.callout.monospacedDigit())

                        if widths.count > 1 {
                            Button("Remove \(percent)%", systemImage: "xmark") {
                                removeWidth(percent)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: .capsule)
                }
            }

            if showInvalidHint {
                Text("Enter a unique percentage between 1 and 100.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var parsedCandidate: Int? {
        guard let value = Int(newPercent.trimmingCharacters(in: .whitespaces)),
              (1 ... 100).contains(value),
              !widths.contains(value)
        else { return nil }

        return value
    }

    private func addWidth() {
        guard let value = parsedCandidate else {
            showInvalidHint = !newPercent.trimmingCharacters(in: .whitespaces).isEmpty
            return
        }

        widths = (widths + [value]).sorted()
        newPercent = ""
        showInvalidHint = false
    }

    private func removeWidth(_ percent: Int) {
        guard widths.count > 1 else { return }

        widths.removeAll { $0 == percent }
    }
}
