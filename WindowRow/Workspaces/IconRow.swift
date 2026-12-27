import Foundation

/// Positions are measured in icon slots relative to the focused app.
struct IconRow: Equatable {
    let positions: [String: Double]
    private let focusIndex: Int?

    static func == (lhs: IconRow, rhs: IconRow) -> Bool {
        lhs.positions == rhs.positions
    }

    init(apps: [String], focused: Int) {
        guard apps.indices.contains(focused) else {
            positions = [:]
            focusIndex = nil
            return
        }

        let center = apps[focused]
        var slots = [center: 0.0]

        if let left = apps[..<focused].last(where: { $0 != center }) {
            slots[left] = -1
        }

        if let right = apps.dropFirst(focused + 1).first(where: { slots[$0] == nil }) {
            slots[right] = 1
        }
        positions = slots
        focusIndex = focused
    }

    private init(positions: [String: Double], focusIndex: Int?) {
        self.positions = positions
        self.focusIndex = focusIndex
    }

    func sliding(to target: IconRow, progress: Double) -> IconRow {
        if progress <= 0 { return self }

        if progress >= 1 { return target }

        let shift = shift(to: target)
        var slots: [String: Double] = [:]
        for id in Set(positions.keys).union(target.positions.keys) {
            let start: Double
            let end: Double

            if let from = positions[id], let to = target.positions[id] {
                start = from
                end = to
            } else if let from = positions[id] {
                start = from
                end = shift >= 0 ? max(2.0, from + shift) : min(-2.0, from + shift)
            } else if let to = target.positions[id] {
                start = shift >= 0 ? min(-2.0, to - shift) : max(2.0, to - shift)
                end = to
            } else {
                continue
            }
            slots[id] = start + (end - start) * progress
        }
        return IconRow(positions: slots, focusIndex: target.focusIndex)
    }

    private func shift(to target: IconRow) -> Double {
        let shared = positions.keys.compactMap { id -> Double? in
            guard let from = positions[id], let to = target.positions[id] else { return nil }

            return to - from
        }

        if !shared.isEmpty {
            return shared.reduce(0, +) / Double(shared.count)
        }

        if let from = focusIndex, let to = target.focusIndex, from != to {
            let delta = to - from
            return delta > 0 ? -Double(min(3, delta)) : Double(min(3, -delta))
        }
        return -3.0
    }
}
