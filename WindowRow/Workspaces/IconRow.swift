import Foundation

/// Positions are measured in icon slots relative to the focused app.
struct IconRow: Equatable {
    let positions: [String: Double]

    init(apps: [String], focused: Int) {
        guard apps.indices.contains(focused) else {
            positions = [:]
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
    }

    private init(positions: [String: Double]) {
        self.positions = positions
    }

    func sliding(to target: IconRow, progress: Double) -> IconRow {
        if progress <= 0 { return self }

        if progress >= 1 { return target }

        var slots: [String: Double] = [:]
        for id in Set(positions.keys).union(target.positions.keys) {
            let start = positions[id] ?? ((target.positions[id] ?? 0) < 0 ? -2.0 : 2.0)
            let end = target.positions[id] ?? (start > 0 ? 2.0 : -2.0)
            slots[id] = start + (end - start) * progress
        }
        return IconRow(positions: slots)
    }
}
