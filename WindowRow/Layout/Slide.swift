import SwiftUI

/// A display consumes the latest target at its own refresh rate. Reversals
/// start at the last drawn position, even if an AX write took several frames.
struct Slide {
    private(set) var position: Int
    private var origin: Int
    private var destination: Int
    private var start: TimeInterval = 0
    private var duration: TimeInterval = 0.095
    private var curve = UnitCurve.linear
    private var lastFrame: TimeInterval?

    init(at position: Int) {
        self.position = position
        origin = position
        destination = position
    }

    var moving: Bool { position != destination }

    static func duration(for distance: Int) -> TimeInterval {
        let span = min(1.0, Double(abs(distance)) / 400.0)
        return 0.095 + 0.085 * span
    }

    mutating func aim(at target: Int, now: TimeInterval, animated: Bool, duration: TimeInterval? = nil) {
        let duration = duration ?? Self.duration(for: target - position)
        retarget(target, at: now, duration: duration, animated: animated, paced: true)
    }

    mutating func scroll(to target: Int, frameStart: TimeInterval, animated: Bool) {
        retarget(target, at: frameStart, duration: 0.095, animated: animated, paced: false)
    }

    private mutating func retarget(
        _ target: Int, at time: TimeInterval, duration: TimeInterval, animated: Bool, paced: Bool
    ) {
        guard animated else {
            self = Slide(at: target)
            return
        }
        guard target != destination else { return }

        // Ease in from rest. Carry speed only when continuing in the same direction.
        let speed = moving ? velocity(at: time) : 0
        origin = position
        destination = target
        start = time
        self.duration = duration
        lastFrame = paced ? time : nil
        guard moving else { return }

        // Give focus and resize more time to settle. Wheel input keeps its
        // symmetric timing with evenly spaced control points.
        let startX = paced ? 0.25 : 1.0 / 3
        let endX = paced ? 0.55 : 2.0 / 3
        // The initial slope is y / x. Bound it to prevent overshooting on retarget.
        let slope = speed * duration / Double(destination - origin)
        curve = .bezier(
            startControlPoint: UnitPoint(x: startX, y: min(1, max(0, slope * startX))),
            endControlPoint: UnitPoint(x: endX, y: 1)
        )
    }

    private func velocity(at time: TimeInterval) -> Double {
        curve.velocity(at: progress(at: time)) * Double(destination - origin) / duration
    }

    private func progress(at time: TimeInterval) -> Double {
        min(1, max(0, (time - start) / duration))
    }

    mutating func advance(to now: TimeInterval, frameStart: TimeInterval? = nil) {
        guard moving else { return }

        // Starting the display link or waiting for a slow AX writer can cost several
        // refreshes. Limit catch-up on focus slides, keeping free scrolling in real time.
        if let frameStart, let lastFrame, now > lastFrame {
            let maximumStep = max(1.0 / 60, now - frameStart)
            start += max(0, now - lastFrame - maximumStep)
            self.lastFrame = now
        }

        let offset = curve.value(at: progress(at: now)) * Double(destination - origin)
        position = origin + Int(offset.rounded())
    }
}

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

    func shift(at index: Int) -> Int {
        guard let presetIndex, index > presetIndex else { return 0 }

        return width.position - targetWidth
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

/// Smoothly glides already-placed columns to their new strip positions when
/// windows open, close, or transition between centered and split layouts.
struct ColumnShifts {
    let duration: TimeInterval
    private var slides: [CGWindowID: Slide] = [:]

    var moving: Bool { slides.values.contains(where: \.moving) }

    init?(
        strip: Strip,
        previousOffsets: [CGWindowID: Int],
        now: TimeInterval,
        scrollDistance: Int = 0
    ) {
        var deltas: [CGWindowID: Int] = [:]
        for (index, id) in strip.order.enumerated() {
            guard let old = previousOffsets[id] else { continue }

            let delta = old - strip.leftEdge(at: index, scrollOffset: 0)
            guard delta != 0 else { continue }

            deltas[id] = delta
        }
        guard !deltas.isEmpty else { return nil }

        let distance = max(scrollDistance, deltas.values.map(abs).max() ?? 0)
        duration = Slide.duration(for: distance)
        for (id, delta) in deltas {
            var slide = Slide(at: delta)
            slide.aim(at: 0, now: now, animated: true, duration: duration)
            slides[id] = slide
        }
    }

    func offset(for id: CGWindowID) -> Int {
        slides[id]?.position ?? 0
    }

    mutating func advance(to time: TimeInterval, frameStart: TimeInterval, animated: Bool) {
        for id in Array(slides.keys) {
            if animated {
                slides[id]?.advance(to: time, frameStart: frameStart)
            } else {
                slides[id] = Slide(at: 0)
            }

            if slides[id]?.moving == false {
                slides[id] = nil
            }
        }
    }
}
