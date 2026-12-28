import AppKit
import Observation

@MainActor
@Observable
final class StripIndicator {
    private(set) var stack: NSImage?
    private(set) var space: SpaceInfo?
    @ObservationIgnored private var lastPresentation: StripPresentation?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var started = 0.0
    @ObservationIgnored private var animation: Animation?

    private enum Animation {
        case focus(IconRow)
        case space(NSImage, NSImage, CGFloat)
    }

    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var row = IconRow(apps: [], focused: 0)
    @ObservationIgnored private var destination = IconRow(apps: [], focused: 0)

    func refresh(_ presentation: StripPresentation, switching: Bool = false) {
        guard presentation != lastPresentation else { return }

        let changingSpace = switching || lastPresentation?.key != presentation.key
        let travel = Self.travel(from: space, to: presentation.space)
        space = presentation.space
        var bundles: [pid_t: String] = [:]
        var resolved = true
        let next = presentation.row { pid in
            if let bundle = bundles[pid] { return bundle }

            guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else {
                resolved = false
                return nil
            }

            bundles[pid] = bundle
            return bundle
        }
        let missing = next.positions.keys.filter { icons[$0] == nil }
        for id in missing {
            if let icon = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon {
                icons[id] = icon
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                icons[id] = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
            } else {
                resolved = false
            }
        }
        // Retry incomplete lookups on the next poll, including missing images.
        lastPresentation = resolved ? presentation : nil
        guard next != destination else {
            if missing.contains(where: { icons[$0] != nil }) { finish() }
            return
        }

        let interruptedSpace = if case .space = animation {
            true
        } else {
            false
        }
        stopAnimation()
        destination = next
        guard let stack, let screen = NSScreen.main, !next.positions.isEmpty,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            finish()
            return
        }

        if changingSpace || interruptedSpace {
            guard let incoming = image(for: next) else {
                finish()
                return
            }

            animation = .space(stack, incoming, travel)
        } else {
            animation = .focus(row)
        }
        started = CACurrentMediaTime()
        let displayLink = screen.displayLink(target: self, selector: #selector(tick(_:)))
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link = displayLink
        displayLink.add(to: .main, forMode: .common)
    }

    /// Keep each group intact. A move to the next desktop enters from the right.
    static func travel(from source: SpaceInfo?, to target: SpaceInfo?) -> CGFloat {
        guard let source, let target, source.index != target.index else { return 0 }

        return target.index > source.index ? 10 : -10
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard sender === link, let animation else { return }

        let progress = min(1, max(0, (sender.targetTimestamp - started) / 0.18))
        guard progress < 1 else {
            finish()
            return
        }

        switch animation {
        case let .focus(start):
            row = start.sliding(to: destination, progress: 1 - pow(1 - progress, 3))
            stack = image(for: row)
        case let .space(outgoing, incoming, travel):
            let amount = progress * progress * (3 - 2 * progress)
            stack = Self.blend(outgoing, incoming, travel: travel, amount: amount)
        }
    }

    private static func blend(_ outgoing: NSImage, _ incoming: NSImage, travel: CGFloat, amount: CGFloat) -> NSImage {
        NSImage(size: outgoing.size, flipped: false) { rect in
            outgoing.draw(
                in: rect.offsetBy(dx: -travel * amount, dy: 0), from: .zero,
                operation: .sourceOver, fraction: 1 - amount
            )
            incoming.draw(
                in: rect.offsetBy(dx: travel * (1 - amount), dy: 0), from: .zero,
                operation: .plusLighter, fraction: amount
            )
            return true
        }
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
        return NSImage(size: NSSize(width: 32, height: 18), flipped: false) { _ in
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
