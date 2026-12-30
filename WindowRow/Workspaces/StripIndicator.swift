import AppKit
import Observation

@MainActor
@Observable
final class StripIndicator {
    static let imageSize = StripIndicatorRenderer.imageSize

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
            guard let outgoing = stack ?? logo,
                  let incoming = StripIndicatorRenderer.image(for: next, icons: icons) ?? logo
            else {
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
        let rate = min(60, screen.maximumFramesPerSecond)
        displayLink.preferredFrameRateRange = NSScreen.preferredFrameRateRange(for: rate)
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
            stack = StripIndicatorRenderer.image(for: row, icons: icons)
        case let .space(outgoing, incoming, transition):
            stack = StripIndicatorRenderer.blend(
                outgoing: outgoing, incoming: incoming, transition: transition, progress: progress
            )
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
        stack = StripIndicatorRenderer.image(for: row, icons: icons)
    }

    func clear() {
        lastPresentation = nil
        needsIcons = false
        space = nil
        destination = IconRow(apps: [], focused: 0)
        icons.removeAll()
        finish()
    }
}
