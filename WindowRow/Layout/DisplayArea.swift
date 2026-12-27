import CoreGraphics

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
