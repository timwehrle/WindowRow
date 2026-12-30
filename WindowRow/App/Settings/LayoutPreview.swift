import SwiftUI

struct LayoutPreview: View {
    let settings: Settings

    var body: some View {
        Canvas { context, size in
            // Use a representative desktop so point-based settings keep their scale.
            let screenWidth = 1440
            let scale = size.width / CGFloat(screenWidth)
            let padding = CGFloat(settings.padding) * scale
            var strip = Strip()
            strip.arrange(
                [1, 2, 3], focused: 1, viewport: screenWidth - 2 * settings.padding,
                settings: settings
            )

            for (index, id) in strip.order.enumerated() {
                let left = strip.leftEdge(at: index, scrollOffset: strip.scroll)
                let rect = CGRect(
                    x: padding + CGFloat(left) * scale, y: padding,
                    width: CGFloat(strip.width(of: id)) * scale, height: size.height - 2 * padding
                )
                let outline = Path(roundedRect: rect, cornerRadius: 6)
                context.fill(outline, with: .color(Color(nsColor: .windowBackgroundColor)))
                context.stroke(outline, with: .color(index == 0 ? .accentColor : .secondary.opacity(0.5)), lineWidth: 1)

                if rect.width > 36, rect.height > 24 {
                    for dot in 0 ..< 3 {
                        let circle = CGRect(x: rect.minX + 7 + CGFloat(dot * 6), y: rect.minY + 7, width: 4, height: 4)
                        context.fill(Path(ellipseIn: circle), with: .color(.secondary.opacity(0.5)))
                    }
                }
            }
        }
        .frame(height: 88)
        .background(Color.accentColor.opacity(0.14).gradient)
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityHidden(true)
    }
}
