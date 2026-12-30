import AppKit
import CoreGraphics

extension NSScreen {
    static func displayAreas(padding: Double, gap: Int) -> [CGDirectDisplayID: DisplayArea] {
        // Convert AppKit's bottom-left coordinates to the window server's top-left origin.
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [:] }

        var areas: [CGDirectDisplayID: DisplayArea] = [:]
        for screen in screens {
            guard let id = screen.displayID else { continue }

            var area = screen.visibleFrame.insetBy(dx: padding, dy: padding)
            area.origin.y = top - area.maxY
            areas[id] = DisplayArea(bounds: CGDisplayBounds(id), viewport: area.alignedToPoints, gap: gap)
        }
        for id in areas.keys {
            let neighbors = areas.compactMap { $0.key == id ? nil : $0.value.bounds }
            areas[id]?.neighbors = neighbors
        }
        return areas
    }

    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func preferredFrameRateRange(for maximumFPS: Int) -> CAFrameRateRange {
        // Let faster fixed-refresh displays choose a supported cadence above 120.
        let maximum = Float(maximumFPS)
        let target = min(120, maximum)
        return CAFrameRateRange(minimum: target, maximum: maximum, preferred: target)
    }

    var preferredFrameRateRange: CAFrameRateRange {
        Self.preferredFrameRateRange(for: maximumFramesPerSecond)
    }
}

extension CGRect {
    var alignedToPoints: CGRect {
        CGRect(
            x: minX.rounded(),
            y: minY.rounded(),
            width: maxX.rounded() - minX.rounded(),
            height: maxY.rounded() - minY.rounded()
        )
    }
}

struct DisplayArea: Equatable, Sendable {
    let bounds: CGRect
    let viewport: CGRect
    var gap = Settings().gap
    var neighbors: [CGRect] = []

    func frame(offset: Int, width: Int) -> CGRect {
        var frame = CGRect(
            x: viewport.minX + CGFloat(offset),
            y: viewport.minY,
            width: CGFloat(width),
            height: viewport.height
        )
        // Follow the strip through the padding. Clamp only at the physical edge,
        // keeping one point visible so the next Space scan still finds the window.
        let left = bounds.minX - frame.width + 1
        let right = bounds.maxX - 1

        if frame.minX < viewport.minX {
            let distance = frame.maxX - viewport.minX + CGFloat(gap)
            let extra = viewport.minX - bounds.minX - CGFloat(gap) - 1
            frame.origin.x = max(
                left,
                frame.minX - adjustment(distance: distance, extra: extra, width: frame.width)
            )
        } else if frame.maxX > viewport.maxX {
            let distance = viewport.maxX - frame.minX + CGFloat(gap)
            let extra = bounds.maxX - viewport.maxX - CGFloat(gap) - 1
            frame.origin.x = min(
                right,
                frame.minX + adjustment(distance: distance, extra: extra, width: frame.width)
            )
        }
        let hiddenLeft = frame.maxX <= viewport.minX
        let hiddenRight = frame.minX >= viewport.maxX

        if neighbors.contains(where: { $0.intersects(frame) }) {
            // A shared edge would place a parked window on the next display.
            if hiddenLeft || hiddenRight {
                // Keep the column on its own side when the row fills the display.
                // A sliver along the bottom remains discoverable without covering the row.
                var parked = frame
                parked.origin.x = hiddenLeft ? bounds.minX : bounds.maxX - frame.width
                parked.origin.y = bounds.maxY - 1

                if !neighbors.contains(where: { $0.intersects(parked) }) { return parked }

                frame.origin.x = hiddenLeft ? right : left

                if !neighbors.contains(where: { $0.intersects(frame) }) {
                    return frame
                }
            }
            frame.origin.x = offset < 0 ? viewport.minX : viewport.maxX - frame.width
        }
        return frame
    }

    /// When the Dock or padding is wider than the gap, spread the remaining
    /// distance to the parking position over the last part of the slide.
    private func adjustment(distance: CGFloat, extra: CGFloat, width: CGFloat) -> CGFloat {
        guard extra > 0 else { return 0 }

        let span = min(width, extra * 2)
        return (extra * (1 - min(1, max(0, distance / span)))).rounded()
    }
}
