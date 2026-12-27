import Foundation

/// A display consumes the latest target at its own refresh rate. Reversals
/// start at the last drawn position, even if an AX write took several frames.
struct Slide {
    private(set) var position: Int
    private var origin: Int
    private var destination: Int
    private var start: TimeInterval = 0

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
            origin = position
            destination = target
            start = now
        }
    }

    mutating func advance(to now: TimeInterval) {
        guard moving else { return }

        let duration = abs(destination - origin) < 120 ? 0.095 : 0.18
        let progress = min(1, max(0, (now - start) / duration))
        let remaining = (1 - progress) * (1 - progress) * (1 - progress)
        position = destination + Int((Double(origin - destination) * remaining).rounded())
    }
}
