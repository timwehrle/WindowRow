import CoreGraphics
import Foundation

/// The strip already holds its final widths. Divider changes animate one edge,
/// while a preset also shifts every column after the resized window.
struct ResizeTransition {
    let id: CGWindowID
    private enum Anchor { case left, center, right }

    private let anchor: Anchor
    private let presetIndex: Int?
    private let targetWidth: Int
    private var width: Slide

    var moving: Bool { width.moving }

    init?(resize: Strip.Resize, strip: Strip, now: TimeInterval, currentWidth: (CGWindowID) -> Int?) {
        guard let neighbor = strip.neighbor(for: resize), let start = currentWidth(neighbor),
              start != strip.width(of: neighbor) else { return nil }

        id = neighbor
        anchor = resize.edge == .right ? .right : .left
        presetIndex = nil
        targetWidth = strip.width(of: neighbor)
        width = Slide(at: start)
        width.aim(at: targetWidth, now: now, animated: true)
    }

    init?(
        preset id: CGWindowID, strip: Strip, start: Int, now: TimeInterval,
        previous: Self? = nil, duration: TimeInterval? = nil
    ) {
        guard let index = strip.order.firstIndex(of: id), start != strip.width(of: id) else { return nil }

        self.id = id
        anchor = strip.order.count == 1 ? .center : .left
        presetIndex = index
        targetWidth = strip.width(of: id)

        if let previous, previous.id == id, previous.presetIndex != nil, previous.width.position == start {
            width = previous.width
        } else {
            width = Slide(at: start)
        }
        width.aim(at: targetWidth, now: now, animated: true, duration: duration)
    }

    mutating func advance(to time: TimeInterval, frameStart: TimeInterval, animated: Bool) {
        if animated {
            width.advance(to: time, frameStart: frameStart)
        } else {
            width = Slide(at: targetWidth)
        }
    }

    /// Keep a preset and its neighboring columns on the same step. A new
    /// focus or user scroll takes priority over waiting for the old window.
    func shouldPause(focused: CGWindowID?, scrolling: Bool, waiting: (CGWindowID) -> Bool) -> Bool {
        presetIndex != nil && focused == id && !scrolling && waiting(id)
    }

    func shift(at index: Int, spacingWidth: (Int) -> Int = { $0 }) -> Int {
        guard let presetIndex, index > presetIndex else { return 0 }

        return spacingWidth(width.position) - targetWidth
    }

    func frame(on screen: DisplayArea, offset: Int) -> CGRect {
        let left = switch anchor {
        case .left: offset
        case .center: max(0, (Int(screen.viewport.width) - width.position) / 2)
        case .right: offset + targetWidth - width.position
        }
        return screen.frame(offset: left, width: width.position)
    }
}

/// Offsets from the final column positions. A native drag owns the window
/// until release, when its actual frame replaces the previous slot.
struct ColumnShifts {
    struct Drop {
        let id: CGWindowID
        let left: Int
        let top: Int

        init(id: CGWindowID, frame: CGRect, viewport: CGRect, scroll: Int) {
            self.id = id
            left = Int((frame.minX - viewport.minX).rounded()) + scroll
            top = Int((frame.minY - viewport.minY).rounded())
        }
    }

    let duration: TimeInterval
    private var slides: [CGWindowID: Slide] = [:]
    private var vertical: (id: CGWindowID, slide: Slide)?

    var moving: Bool { !slides.isEmpty || vertical != nil }

    init?(
        strip: Strip,
        previousOffsets: [CGWindowID: Int],
        now: TimeInterval,
        scrollDistance: Int = 0,
        previous: ColumnShifts? = nil,
        excluding held: CGWindowID? = nil,
        drop: Drop? = nil
    ) {
        var deltas: [CGWindowID: Int] = [:]
        for (index, id) in strip.order.enumerated() where id != held {
            guard let old = drop?.id == id ? drop?.left : previousOffsets[id] else { continue }

            let delta = old - strip.leftEdge(at: index, scrollOffset: 0)
            guard delta != 0 else { continue }

            deltas[id] = delta
        }

        if let drop, drop.top != 0 {
            vertical = (drop.id, Slide(at: drop.top))
        } else if drop == nil, let active = previous?.vertical, active.id != held,
                  previousOffsets[active.id] != nil, strip.order.contains(active.id)
        {
            vertical = active
        }
        guard !deltas.isEmpty || vertical != nil else { return nil }

        let distance = max(scrollDistance, deltas.values.map(abs).max() ?? 0, abs(vertical?.slide.position ?? 0))
        duration = Slide.duration(for: distance)
        vertical?.slide.aim(at: 0, now: now, animated: true, duration: duration)
        for (id, delta) in deltas {
            // Repeated drag scans in the same slot must not restart easing.
            if let active = previous?.slides[id], active.position == delta, id != drop?.id {
                slides[id] = active
                continue
            }
            var slide = Slide(at: delta)
            slide.aim(at: 0, now: now, animated: true, duration: duration)
            slides[id] = slide
        }
    }

    func offset(for id: CGWindowID) -> Int {
        slides[id]?.position ?? 0
    }

    func verticalOffset(for id: CGWindowID) -> Int {
        guard let vertical, vertical.id == id else { return 0 }

        return vertical.slide.position
    }

    mutating func advance(to time: TimeInterval, frameStart: TimeInterval, animated: Bool) {
        guard animated else {
            slides.removeAll()
            vertical = nil
            return
        }

        vertical?.slide.advance(to: time, frameStart: frameStart)

        if vertical?.slide.moving == false { vertical = nil }

        for id in Array(slides.keys) {
            slides[id]?.advance(to: time, frameStart: frameStart)

            if slides[id]?.moving == false {
                slides[id] = nil
            }
        }
    }
}
