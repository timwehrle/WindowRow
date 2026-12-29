import AppKit
import SwiftUI

struct SpaceTransition: Equatable, Sendable {
    struct Layer: Equatable, Sendable {
        let offsetX: CGFloat
        let scale: CGFloat
        let opacity: CGFloat
    }

    static let duration: TimeInterval = 0.26
    private static let curve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.25, y: 0),
        endControlPoint: UnitPoint(x: 0.25, y: 1)
    )

    let direction: CGFloat

    init(from source: SpaceInfo?, to target: SpaceInfo?) {
        guard let source, let target, source.index != target.index else {
            direction = 0
            return
        }

        direction = target.index > source.index ? 1 : -1
    }

    func outgoing(at progress: Double) -> Layer {
        layer(at: progress, incoming: false)
    }

    func incoming(at progress: Double) -> Layer {
        layer(at: progress, incoming: true)
    }

    private func layer(at progress: Double, incoming: Bool) -> Layer {
        let travel = Self.curve.value(at: min(1, max(0, progress)))
        // Keep both stacks on the same timeline so the menu bar never fades through a gap.
        let phase = min(1, max(0, (travel - 0.15) / 0.7))
        let opacity = phase * phase * (3 - 2 * phase)
        let offset = direction * (incoming ? 1 - travel : -travel)
        return Layer(
            offsetX: 12 * offset,
            scale: 1 - 0.06 * abs(offset),
            opacity: incoming ? opacity : 1 - opacity
        )
    }
}

@MainActor
enum StripIndicatorRenderer {
    static let imageSize = NSSize(width: 32, height: 18)

    static func image(for frame: IconRow, icons: [String: NSImage]) -> NSImage? {
        let items = frame.positions.compactMap { id, position in
            icons[id].map { (icon: $0, position: position) }
        }.sorted { abs($0.position) > abs($1.position) }
        guard !items.isEmpty else { return nil }

        // MenuBarExtra accepts one image. Keep its width stable as icons move
        // through the center, drawing the nearest icon last.
        return NSImage(size: imageSize, flipped: false) { _ in
            for (icon, position) in items {
                let distance = abs(position)
                guard distance < 2 else { continue }

                let size = 18 - 4 * min(1, distance)
                let x = 16 + 8 * position - size / 2
                let rect = CGRect(x: x, y: (18 - size) / 2, width: size, height: size)
                icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: min(1, 2 - distance))
            }
            return true
        }
    }

    static func blend(
        outgoing: NSImage,
        incoming: NSImage,
        transition: SpaceTransition,
        progress: Double
    ) -> NSImage {
        NSImage(size: imageSize, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            context.interpolationQuality = .high

            draw(outgoing, layer: transition.outgoing(at: progress), in: rect, context: context)
            draw(incoming, layer: transition.incoming(at: progress), in: rect, context: context)
            return true
        }
    }

    private static func draw(
        _ image: NSImage,
        layer: SpaceTransition.Layer,
        in rect: CGRect,
        context: CGContext
    ) {
        guard layer.opacity > 0.005 else { return }

        let feather = min(1, abs(layer.offsetX) / 4)
        context.saveGState()

        let isolated = feather > 0.01 || image.isTemplate

        if isolated {
            context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        }

        context.saveGState()
        context.translateBy(x: rect.midX + layer.offsetX, y: rect.midY)
        context.scaleBy(x: layer.scale, y: layer.scale)
        context.translateBy(x: -rect.midX, y: -rect.midY)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: layer.opacity)
        // Composited frames are full color, so tint only the template layer.
        if image.isTemplate {
            NSColor.labelColor.setFill()
            rect.fill(using: .sourceIn)
        }
        context.restoreGState()

        if feather > 0.01 {
            applyEdgeFeather(in: rect, strength: feather, context: context)
        }

        if isolated { context.endTransparencyLayer() }
        context.restoreGState()
    }

    private static func applyEdgeFeather(in rect: CGRect, strength: CGFloat, context: CGContext) {
        let edgeAlpha = 1 - strength
        let colors = [
            CGColor(gray: 0, alpha: edgeAlpha),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: edgeAlpha)
        ] as CFArray
        let locations: [CGFloat] = [0, 0.125, 0.875, 1]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceGray(),
            colors: colors,
            locations: locations
        ) else { return }

        context.saveGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.midY),
            end: CGPoint(x: rect.maxX, y: rect.midY),
            options: []
        )
        context.restoreGState()
    }
}
