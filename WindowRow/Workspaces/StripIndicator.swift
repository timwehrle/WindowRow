import AppKit
import Observation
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
@Observable
final class StripIndicator {
    static let imageSize = NSSize(width: 32, height: 18)

    private(set) var stack: NSImage?
    @ObservationIgnored var logo: NSImage?
    private(set) var space: SpaceInfo?
    @ObservationIgnored private var lastPresentation: StripPresentation?
    @ObservationIgnored private var needsIcons = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var started = 0.0
    @ObservationIgnored private var animation: Animation?

    private enum Animation {
        case focus(IconRow)
        case space(outgoing: NSImage, incoming: NSImage, transition: SpaceTransition)

        var duration: TimeInterval {
            switch self {
            case .focus: 0.18
            case .space: SpaceTransition.duration
            }
        }
    }

    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var row = IconRow(apps: [], focused: 0)
    @ObservationIgnored private var destination = IconRow(apps: [], focused: 0)

    private let bundleID: (pid_t) -> String?
    private let loadIcon: @MainActor (String) -> NSImage?

    init(
        bundleID: @escaping (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
        loadIcon: @escaping @MainActor (String) -> NSImage? = StripIndicator.applicationIcon
    ) {
        self.bundleID = bundleID
        self.loadIcon = loadIcon
    }

    private static func applicationIcon(_ id: String) -> NSImage? {
        if let icon = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon {
            return icon
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }

        return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }

    func retryMissingIcons() {
        if needsIcons, let lastPresentation { refresh(lastPresentation) }
    }

    func refresh(_ presentation: StripPresentation, switching: Bool = false) {
        guard presentation != lastPresentation || needsIcons else { return }

        let previousSpace = space
        let hasPrevious = lastPresentation != nil
        let changingSpace = hasPrevious && (switching || lastPresentation?.key != presentation.key)
        let transition = SpaceTransition(from: previousSpace, to: presentation.space)
        space = presentation.space
        let (next, resolved, loadedNewIcon) = resolveRow(from: presentation)
        lastPresentation = presentation
        needsIcons = !resolved
        let spaceChanged = changingSpace && previousSpace?.id != presentation.space?.id
        guard next != destination || spaceChanged else {
            if loadedNewIcon { finish() }
            return
        }

        let interruptedSpace = if case .space = animation {
            true
        } else {
            false
        }
        stopAnimation()
        destination = next
        guard hasPrevious, let screen = NSScreen.main,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            finish()
            return
        }

        if changingSpace || interruptedSpace {
            guard let outgoing = stack ?? logo, let incoming = image(for: next) ?? logo else {
                finish()
                return
            }

            startAnimation(.space(outgoing: outgoing, incoming: incoming, transition: transition), on: screen)
        } else if stack != nil, !next.positions.isEmpty {
            startAnimation(.focus(row), on: screen)
        } else {
            finish()
        }
    }

    private func resolveRow(from presentation: StripPresentation) -> (row: IconRow, resolved: Bool, loadedIcon: Bool) {
        var bundles: [pid_t: String] = [:]
        var resolved = true
        let next = presentation.row { pid in
            if let bundle = bundles[pid] { return bundle }

            guard let bundle = bundleID(pid) else {
                resolved = false
                return nil
            }

            bundles[pid] = bundle
            return bundle
        }
        let missing = next.positions.keys.filter { icons[$0] == nil }
        for id in missing {
            if let icon = loadIcon(id) {
                icons[id] = icon
            } else {
                resolved = false
            }
        }
        return (next, resolved, missing.contains { icons[$0] != nil })
    }

    private func startAnimation(_ next: Animation, on screen: NSScreen) {
        animation = next
        started = CACurrentMediaTime()
        let displayLink = screen.displayLink(target: self, selector: #selector(tick(_:)))
        displayLink.preferredFrameRateRange = WindowManager.frameRate(for: screen.maximumFramesPerSecond)
        link = displayLink
        displayLink.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard sender === link, let animation else { return }

        advance(to: min(1, max(0, (sender.targetTimestamp - started) / animation.duration)))
    }

    func advance(to progress: Double) {
        guard let animation else { return }
        guard progress < 1 else {
            finish()
            return
        }

        switch animation {
        case let .focus(start):
            row = start.sliding(to: destination, progress: 1 - pow(1 - progress, 3))
            stack = image(for: row)
        case let .space(outgoing, incoming, transition):
            stack = Self.blend(outgoing: outgoing, incoming: incoming, transition: transition, progress: progress)
        }
    }

    private static func blend(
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

    private func stopAnimation() {
        link?.invalidate()
        link = nil
        animation = nil
    }

    private func finish() {
        stopAnimation()
        row = destination

        if icons.count > 32 {
            icons = icons.filter { row.positions[$0.key] != nil }
        }
        stack = image(for: row)
    }

    func clear() {
        lastPresentation = nil
        needsIcons = false
        space = nil
        destination = IconRow(apps: [], focused: 0)
        icons.removeAll()
        finish()
    }

    private func image(for frame: IconRow) -> NSImage? {
        let items = frame.positions.compactMap { id, position in
            icons[id].map { (icon: $0, position: position) }
        }.sorted { abs($0.position) > abs($1.position) }
        guard !items.isEmpty else { return nil }

        // MenuBarExtra accepts one image. Keep its width stable as icons move
        // through the center, drawing the nearest icon last.
        return NSImage(size: Self.imageSize, flipped: false) { _ in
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
}
