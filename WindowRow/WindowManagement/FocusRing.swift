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
    func waitForPlacement(
        readFrame: @Sendable (CGWindowID) -> CGRect? = currentWindowFrame
    ) async -> Bool {
        var matched = false
        for _ in 0 ..< 12 {
            guard !Task.isCancelled else { return false }

            let matches = readFrame(id) == frame

            if matches, matched { return true }
            matched = matches
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch { return false }
        }
        return false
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
                let ready = await ring.waitForPlacement()
                guard let self, !Task.isCancelled else { return }

                pending = nil
                confirmation = nil
                guard ready else { return }

                needsConfirmation = false
                apply(ring, settings: settings)
            }
            return
        }
        guard let top = NSScreen.screens.first?.frame.maxY else { return }

        let rect = ring.panelFrame(screenTop: top, width: settings.width)
        let window = panel ?? makePanel(rect)
        panel = window

        if let previous = current?.id, previous != ring.id { window.orderOut(nil) }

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

        if current?.id != ring.id, settings.duration > 0, !workspace.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = Double(settings.duration) / 1000
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "opacity")
        }
        window.order(.below, relativeTo: Int(ring.id))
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
