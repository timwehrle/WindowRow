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

    mutating func aim(at target: Int, now: TimeInterval, animated: Bool) {
        let duration = abs(target - position) < 120 ? 0.095 : 0.18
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
    private let anchorRight: Bool
    private let presetIndex: Int?
    private let targetWidth: Int
    private var width: Slide

    var moving: Bool { width.moving }

    init?(resize: Strip.Resize, strip: Strip, now: TimeInterval, currentWidth: (CGWindowID) -> Int?) {
        guard let neighbor = strip.neighbor(for: resize), let start = currentWidth(neighbor),
              start != strip.width(of: neighbor) else { return nil }

        id = neighbor
        anchorRight = resize.edge == .right
        presetIndex = nil
        targetWidth = strip.width(of: neighbor)
        width = Slide(at: start)
        width.aim(at: targetWidth, now: now, animated: true)
    }

    init?(preset id: CGWindowID, strip: Strip, start: Int, now: TimeInterval, previous: Self? = nil) {
        guard let index = strip.order.firstIndex(of: id), start != strip.width(of: id) else { return nil }

        self.id = id
        anchorRight = false
        presetIndex = index
        targetWidth = strip.width(of: id)

        if let previous, previous.id == id, previous.presetIndex != nil, previous.width.position == start {
            width = previous.width
        } else {
            width = Slide(at: start)
        }
        width.aim(at: targetWidth, now: now, animated: true)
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
        let left = anchorRight ? offset + targetWidth - width.position : offset
        return screen.frame(offset: left, width: width.position)
    }
}
