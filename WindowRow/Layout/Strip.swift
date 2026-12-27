import CoreGraphics

struct Strip {
    private(set) var order: [CGWindowID] = []
    private var focus: CGWindowID?
    private(set) var scroll = 0
    private var manualScroll = false
    private var stride = 0
    private(set) var width = 0
    private var end = 0

    func neighbor(of current: CGWindowID?, steps: Int) -> CGWindowID? {
        guard !order.isEmpty else { return nil }
        guard let index = order.firstIndex(where: { $0 == (current ?? focus) }) else {
            return steps < 0 ? order.last : order.first
        }

        return order[(index + steps % order.count + order.count) % order.count]
    }

    mutating func pan(by delta: Int) {
        manualScroll = true
        scroll = min(end, max(0, scroll + delta))
    }

    func leftEdge(at index: Int, scrollOffset: Int) -> Int {
        index * stride - scrollOffset
    }

    @discardableResult
    mutating func arrange(
        _ visible: [CGWindowID],
        focused: CGWindowID?,
        viewport: Int,
        settings: Settings,
        drag: (id: CGWindowID, center: Int)? = nil
    ) -> Strip {
        // WindowServer reports front-to-back order, which changes whenever focus moves.
        let live = Set(visible)
        order.removeAll { !live.contains($0) }
        var known = Set(order)
        for id in visible where known.insert(id).inserted {
            order.append(id)
        }

        let column = settings.columnWidth ?? max(64, (viewport - settings.gap) / 2)
        width = min(viewport, column)
        let step = column + settings.gap

        if stride > 0, step != stride {
            scroll = (scroll + stride / 2) / stride * step
        }
        stride = step

        let previousFocus = focus

        if let drag, let from = order.firstIndex(of: drag.id) {
            let slot = max(0, drag.center + scroll + settings.gap / 2) / step
            order.remove(at: from)
            order.insert(drag.id, at: min(slot, order.count))
            focus = drag.id
        } else if let focused, live.contains(focused) {
            focus = focused
        } else if focus.map(live.contains) != true {
            focus = order.first
        }

        let left = (order.firstIndex { $0 == focus } ?? 0) * step
        let room = viewport - width
        end = max(0, (order.count - 1) * step - room)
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
}
