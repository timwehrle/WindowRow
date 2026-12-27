import Foundation

/// A display consumes the latest target at its own refresh rate. Reversals
/// start at the last drawn position, even if an AX write took several frames.
struct Slide {
    private(set) var position: Int
    private var origin: Int
    private var destination: Int
    private var start: TimeInterval = 0
    private var duration: TimeInterval = 0.095
    private var initialSlope = 0.0

    init(at position: Int) {
        self.position = position
        origin = position
        destination = position
    }

    var moving: Bool { position != destination }

    mutating func aim(at target: Int, now: TimeInterval, animated: Bool) {
        if !animated {
            self = Slide(at: target)
        } else if target != destination {
            let speed = moving ? velocity(at: now) : 0
            origin = position
            destination = target
            start = now
            duration = abs(destination - origin) < 120 ? 0.095 : 0.18
            // A slope of three gives keyboard navigation its cubic ease-out.
            let limit = 3 * Double(destination - origin)
            initialSlope = speed * limit > 0 ? min(abs(limit), abs(speed * duration)) * (limit > 0 ? 1 : -1) : limit
        }
    }

    mutating func scroll(to target: Int, frameStart: TimeInterval, animated: Bool) {
        guard animated else {
            self = Slide(at: target)
            return
        }
        guard target != destination else { return }

        // Match the previous curve's velocity at the tick boundary. Limit the
        // new slope to keep the curve monotone, dropping momentum on reversal.
        let velocity = moving ? velocity(at: frameStart) : 0
        origin = position
        destination = target
        start = frameStart
        duration = 0.095
        let limit = 3 * Double(destination - origin)
        initialSlope = min(max(0, limit), max(min(0, limit), velocity * duration))
    }

    private func velocity(at time: TimeInterval) -> Double {
        let progress = progress(at: time)
        let slope = 6 * Double(destination - origin) * progress + initialSlope * (1 - 3 * progress)
        return (1 - progress) * slope / duration
    }

    private func progress(at time: TimeInterval) -> Double {
        min(1, max(0, (time - start) / duration))
    }

    mutating func advance(to now: TimeInterval) {
        guard moving else { return }

        // Cubic Hermite interpolation with zero velocity at the destination.
        let progress = progress(at: now)
        let remaining = 1 - progress
        let distance = Double(destination - origin)
        let offset = progress * progress * (3 - 2 * progress) * distance
            + progress * remaining * remaining * initialSlope
        position = origin + Int(offset.rounded())
    }
}
