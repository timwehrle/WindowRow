import AppKit

struct FocusRing: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    var windowRadius: Double?

    static var fallbackRadius: Double {
        if #available(macOS 27, *) { return 16 }

        if #available(macOS 26, *) { return 26 }
        return 10
    }

    func outerRadius(_ settings: Settings.Focus) -> Double {
        let radius = settings.radius ?? windowRadius ?? Self.fallbackRadius
        return radius == 0 ? 0 : radius + settings.width
    }

    func panelFrame(screenTop: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: screenTop - frame.maxY, width: frame.width, height: frame.height)
            .insetBy(dx: -width, dy: -width)
    }

    /// Mission Control transforms the app window independently of our border panel.
    /// A completed AX move alone doesn't mean the final frame is on screen yet.
    @concurrent
    func confirmedFrame(
        readFrame: @Sendable (CGWindowID) -> CGRect? = currentWindowFrame
    ) async -> CGRect? {
        var previous: CGRect?
        for _ in 0 ..< 12 {
            guard !Task.isCancelled else { return nil }

            let actual = readFrame(id)

            if let actual, actual == previous,
               abs(actual.minX - frame.minX) <= 1, abs(actual.minY - frame.minY) <= 1
            {
                return actual
            }
            previous = actual
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch { return nil }
        }
        return previous
    }
}

extension Settings.Focus {
    var borderColor: NSColor {
        guard let color else { return .controlAccentColor }

        return NSColor(
            srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
            blue: CGFloat(color.blue) / 255, alpha: 1
        )
    }

    mutating func setColor(_ selected: NSColor) {
        guard let rgb = selected.usingColorSpace(.sRGB) else { return }

        func byte(_ component: CGFloat) -> UInt8 {
            UInt8(clamping: Int((component * 255).rounded()))
        }
        color = RGB(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent))
    }
}

@MainActor
final class FocusPanel {
    private var panel: NSPanel?
    private var needsConfirmation = false
    private var confirmation: Task<Void, Never>?
    private var pending: (ring: FocusRing, settings: Settings.Focus)?
    private(set) var current: FocusRing?

    var requested: FocusRing? { pending?.ring ?? current }

    func windowUnderPointer() -> Int {
        let point = NSEvent.mouseLocation
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0, number == panel?.windowNumber else { return number }

        return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number)
    }

    func beginTransition() {
        clear()
        needsConfirmation = true
    }

    func clear() {
        confirmation?.cancel()
        confirmation = nil
        pending = nil
        panel?.contentView?.layer?.removeAnimation(forKey: "opacity")
        panel?.orderOut(nil)
        current = nil
    }

    func apply(_ ring: FocusRing?, settings: Settings.Focus) {
        guard settings.style == .border, settings.opacity > 0, let ring else {
            if current != nil || pending != nil { clear() }
            return
        }

        if needsConfirmation {
            guard pending?.ring != ring || pending?.settings != settings else { return }

            confirmation?.cancel()
            pending = (ring, settings)
            confirmation = Task { [weak self] in
                let observed = await ring.confirmedFrame()
                guard let self, !Task.isCancelled else { return }

                pending = nil
                confirmation = nil
                needsConfirmation = false
                guard let observed else { return }

                apply(FocusRing(id: ring.id, frame: observed, windowRadius: ring.windowRadius), settings: settings)
            }
            return
        }
        guard let top = NSScreen.screens.first?.frame.maxY else { return }

        let rect = ring.panelFrame(screenTop: top, width: settings.width)
        let window = panel ?? makePanel(rect)
        panel = window

        if window.frame != rect {
            if window.frame.size == rect.size {
                window.setFrameOrigin(rect.origin)
            } else {
                window.setFrame(rect, display: false)
            }
        }

        let layer = window.contentView?.layer
        let workspace = NSWorkspace.shared
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The panel and the app can reach the compositor on different frames.
        // Leave the center transparent even while the target is moving.
        layer?.borderColor = settings.borderColor.cgColor
        layer?.borderWidth = settings.width
        layer?.cornerRadius = ring.outerRadius(settings)
        layer?.opacity = workspace.accessibilityDisplayShouldIncreaseContrast ? 1 : Float(settings.opacity)
        CATransaction.commit()

        if settings.duration == 0 || workspace.accessibilityDisplayShouldReduceMotion {
            layer?.removeAnimation(forKey: "opacity")
        } else if current?.id != ring.id {
            let fade = CABasicAnimation(keyPath: "opacity")
            // Keep a visible cue when focus changes faster than the fade can finish.
            fade.fromValue = current == nil ? 0 : (layer?.opacity ?? 1) * 0.35
            fade.duration = Double(settings.duration) / 1000
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "opacity")
        }

        if current?.id != ring.id || current == ring { window.order(.below, relativeTo: Int(ring.id)) }
        current = ring
    }

    private func makePanel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .normal
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.contentView?.layer = CALayer()
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerCurve = .continuous
        panel.contentView?.setAccessibilityElement(false)

        if panel.windowNumber > 0 {
            setWindowExposeFade(CGWindowID(panel.windowNumber))
        }
        return panel
    }
}
