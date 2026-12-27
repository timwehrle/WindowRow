import AppKit

struct FocusRing: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect

    func panelFrame(screenTop: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: screenTop - frame.maxY, width: frame.width, height: frame.height)
            .insetBy(dx: -width, dy: -width)
    }
}

@MainActor
final class FocusPanel {
    private var panel: NSPanel?
    private var previous: CGWindowID?

    func windowUnderPointer() -> Int {
        let point = NSEvent.mouseLocation
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0, number == panel?.windowNumber else { return number }

        return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number)
    }

    func clear() {
        panel?.orderOut(nil)
        previous = nil
    }

    func apply(_ ring: FocusRing?, settings: Settings.Focus) {
        guard settings.style == .border, settings.opacity > 0, let ring,
              let top = NSScreen.screens.first?.frame.maxY
        else {
            if previous != nil { clear() }
            return
        }

        let rect = ring.panelFrame(screenTop: top, width: settings.width)
        let window = panel ?? makePanel(rect)
        panel = window

        if let previous, previous != ring.id { window.orderOut(nil) }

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
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = settings.width
        layer?.cornerRadius = settings.radius + settings.width
        layer?.opacity = workspace.accessibilityDisplayShouldIncreaseContrast ? 1 : Float(settings.opacity)
        CATransaction.commit()

        if previous != ring.id, settings.duration > 0, !workspace.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = Double(settings.duration) / 1000
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "opacity")
        }
        window.order(.below, relativeTo: Int(ring.id))
        previous = ring.id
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
        return panel
    }
}
