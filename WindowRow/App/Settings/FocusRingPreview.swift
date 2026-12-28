import SwiftUI

struct FocusRingPreview: View {
    let focus: Settings.Focus

    var body: some View {
        let previewRadius = min(22, focus.radius ?? 12)
        HStack {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: previewRadius)
                    .fill(.windowBackground)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 5) {
                            Circle().fill(.red.opacity(0.75)).frame(width: 8, height: 8)
                            Circle().fill(.yellow.opacity(0.75)).frame(width: 8, height: 8)
                            Circle().fill(.green.opacity(0.75)).frame(width: 8, height: 8)
                        }
                        .padding(10)
                    }
                    .overlay {
                        Text(focus.style == .border ? "Focused Window" : "Native macOS Focus")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    .overlay {
                        if focus.style == .border, focus.opacity > 0 {
                            RoundedRectangle(cornerRadius: previewRadius + focus.width)
                                .stroke(Color(nsColor: focus.borderColor), lineWidth: focus.width)
                                .opacity(focus.opacity)
                                .padding(-focus.width / 2)
                        }
                    }
            }
            .frame(width: 240, height: 76)
            .padding(.vertical, 8)
            Spacer()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus ring preview")
    }
}
