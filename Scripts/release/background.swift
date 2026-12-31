import AppKit

// Finder draws the two icons and their labels over this artwork.
let size = NSSize(width: 640, height: 384)
let image = NSImage(size: size)
let blue = NSColor(srgbRed: 0.02, green: 0.38, blue: 0.81, alpha: 1)

func drawBackground() {
    NSGradient(colors: [
        NSColor(srgbRed: 0.72, green: 0.9, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.45, green: 0.62, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.72, green: 0.67, blue: 0.98, alpha: 1)
    ])?.draw(in: NSRect(origin: .zero, size: size), angle: -30)

    let wave = NSBezierPath()
    wave.move(to: .zero)
    wave.line(to: NSPoint(x: 0, y: 310))
    wave.curve(
        to: NSPoint(x: 640, y: 360),
        controlPoint1: NSPoint(x: 200, y: 260),
        controlPoint2: NSPoint(x: 370, y: -200)
    )
    wave.line(to: NSPoint(x: 640, y: 0))
    wave.close()
    NSGradient(starting: blue, ending: .cyan)?.draw(in: wave, angle: 115)

    for x in [-488, 56, 600] {
        let focused = x == 56
        let rect = NSRect(x: x, y: 42, width: 528, height: 300)
        let card = NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 20
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.shadowColor = NSColor(srgbRed: 0.06, green: 0.15, blue: 0.45, alpha: 0.22)
        shadow.set()
        NSColor.white.withAlphaComponent(focused ? 0.96 : 0.55).setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.7).setStroke()
        card.stroke()
    }

    for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 76 + 16 * index, y: 317, width: 10, height: 10)).fill()
    }

    func centered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        line.draw(at: NSPoint(x: (size.width - line.size().width) / 2, y: y))
    }
    centered("Window Row", y: 269, font: .systemFont(ofSize: 28, weight: .semibold), color: .black)
    centered(
        "Drag Window Row to Applications to install.", y: 241,
        font: .systemFont(ofSize: 15), color: NSColor(white: 0.32, alpha: 1)
    )

    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 4
    arrow.move(to: NSPoint(x: 294, y: 162))
    arrow.line(to: NSPoint(x: 346, y: 162))
    arrow.move(to: NSPoint(x: 334, y: 174))
    arrow.line(to: NSPoint(x: 346, y: 162))
    arrow.line(to: NSPoint(x: 334, y: 150))
    blue.setStroke()
    arrow.stroke()
}

for scale in [1, 2] {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 384 * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    drawBackground()
    NSGraphicsContext.restoreGraphicsState()
    bitmap.size = size
    image.addRepresentation(bitmap)
}

guard let data = image.tiffRepresentation else { throw CocoaError(.fileWriteUnknown) }

try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
