import CoreGraphics

struct Strip {
    private(set) var order: [CGWindowID] = []
    private(set) var focus: CGWindowID?
    private(set) var scroll = 0
    // A window can still belong to this Space while missing from the visible list.
    // Keep its slot without reserving screen space or making it a navigation target.
    private var slots: [CGWindowID] = []
    private var manualScroll = false
    private var defaultStep = 0
    private var defaultWidth = 0
    private var widths: [CGWindowID: Int] = [:]
    private var offsets: [Int] = []
    private var end = 0

    func neighbor(
        of current: CGWindowID?,
        steps: Int,
        wrapping: Bool = true,
        available: (CGWindowID) -> Bool = { _ in true }
    ) -> CGWindowID? {
        let indices = order.indices.filter { available(order[$0]) }
        guard !indices.isEmpty else { return nil }
        guard let anchor = order.firstIndex(where: { $0 == (current ?? focus) }) else {
            return order[indices[steps < 0 ? indices.count - 1 : 0]]
        }

        // An unavailable window keeps its slot. Start on its nearest available
        // neighbor in the requested direction, even when focus is still there.
        let before = indices.prefix { $0 < anchor }.count
        let skip = steps > 0 && !indices.contains(anchor) ? 1 : 0

        if !wrapping {
            let offset = min(indices.count - 1, max(0, before + steps - skip))
            let target = indices[offset]
            guard steps > 0 ? target > anchor : target < anchor else { return nil }

            return order[target]
        }

        let offset = (before + steps % indices.count - skip + indices.count) % indices.count
        return order[indices[offset]]
    }

    mutating func pan(by delta: Int) {
        manualScroll = true
        scroll = min(end, max(0, scroll + delta))
    }

    /// Change focus only after the current column has left the viewport.
    /// Keep the user's scroll offset when macOS confirms the new focus.
    mutating func settleFocus(current: CGWindowID, viewport: Int, available: (CGWindowID) -> Bool) -> CGWindowID? {
        guard manualScroll, current == focus, let index = order.firstIndex(of: current) else { return nil }

        func overlap(_ index: Int) -> Int {
            let left = offsets[index] - scroll
            return min(viewport, left + width(of: order[index])) - max(0, left)
        }
        guard overlap(index) <= 0 else { return nil }

        let candidates = order.indices.filter { overlap($0) > 0 && available(order[$0]) }
        guard let best = candidates.max(by: {
            let first = overlap($0), second = overlap($1)
            return first == second ? abs($0 - index) > abs($1 - index) : first < second
        }) else { return nil }

        focus = order[best]
        return focus
    }

    struct Resize {
        enum Edge { case left, right }

        let id: CGWindowID
        let edge: Edge
        let width: Int
    }

    func width(of id: CGWindowID) -> Int {
        widths[id] ?? defaultWidth
    }

    func leftEdge(at index: Int, scrollOffset: Int) -> Int {
        offsets[index] - scrollOffset
    }

    @discardableResult
    mutating func arrange(
        _ visible: [CGWindowID],
        focused: CGWindowID?,
        viewport: Int,
        settings: Settings,
        drag: (id: CGWindowID, center: Int)? = nil,
        resize: Resize? = nil,
        retainMissing: (CGWindowID) -> Bool = { _ in false }
    ) -> Strip {
        // WindowServer reports front-to-back order, which changes whenever focus moves.
        let live = Set(visible)
        slots.removeAll { !live.contains($0) && !retainMissing($0) }
        var known = Set(slots)
        for id in visible where known.insert(id).inserted {
            slots.append(id)
        }
        order = slots.filter(live.contains)

        let column = settings.columnWidth ?? max(64, (viewport - settings.gap) / 2)
        let step = column + settings.gap

        if defaultStep > 0, step != defaultStep || defaultWidth != min(viewport, column) {
            let anchor = offsets.indices.min { abs(offsets[$0] - scroll) < abs(offsets[$1] - scroll) }
            scroll = (anchor ?? 0) * step
            widths.removeAll()
        }
        defaultWidth = min(viewport, column)
        defaultStep = step
        widths = widths.filter { known.contains($0.key) }

        if let resize {
            adjustWidths(resize, viewport: viewport)
        }
        let previousFocus = focus

        if let drag, let from = order.firstIndex(of: drag.id) {
            order.remove(at: from)
            // Measure adjacent centers without the dragged window so that a
            // wider column crossing a narrower one cannot flip back on polling.
            let center = drag.center + scroll
            var start = width(of: drag.id) / 2
            let slot = order.firstIndex { id in
                let midpoint = start + (width(of: id) + settings.gap) / 2
                start += width(of: id) + settings.gap
                return center < midpoint
            }
            order.insert(drag.id, at: slot ?? order.endIndex)
            var visibleIndex = 0
            for index in slots.indices where live.contains(slots[index]) {
                slots[index] = order[visibleIndex]
                visibleIndex += 1
            }
            focus = drag.id
        } else if let focused, live.contains(focused) {
            focus = focused
        } else if focus.map(live.contains) != true {
            focus = order.first
        }

        updateOffsets(gap: settings.gap)
        let left = order.firstIndex { $0 == focus }.map { offsets[$0] } ?? 0
        let room = viewport - (focus.map(width) ?? defaultWidth)
        end = max(0, (offsets.last ?? 0) + (order.last.map(width) ?? 0) - viewport)
        // Polling reports the same focus during a gesture. Reveal only on a real focus change.
        if focus != previousFocus || drag != nil || end == 0 {
            manualScroll = false
        }

        if manualScroll {
            scroll = min(end, scroll)
        } else {
            scroll = min(end, left, max(scroll, left - room))
        }

        return self
    }

    private mutating func adjustWidths(_ resize: Resize, viewport: Int) {
        guard let index = order.firstIndex(of: resize.id) else { return }

        let adjacent = index + (resize.edge == .left ? -1 : 1)
        let requested = min(viewport, max(64, resize.width))
        guard order.indices.contains(adjacent) else {
            widths[resize.id] = requested
            return
        }

        // Use the absolute width from the native drag. Repeated polls of the
        // same mouse position must not apply the divider movement twice.
        let neighbor = order[adjacent]
        let total = width(of: resize.id) + width(of: neighbor)
        let adjusted = max(total - viewport, min(requested, total - 64))
        widths[resize.id] = adjusted
        widths[neighbor] = total - adjusted
    }

    private mutating func updateOffsets(gap: Int) {
        offsets.removeAll(keepingCapacity: true)
        var offset = 0
        for id in order {
            offsets.append(offset)
            offset += widths[id].map { $0 + gap } ?? defaultStep
        }
    }
}
