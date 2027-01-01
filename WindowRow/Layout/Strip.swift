import CoreGraphics

struct Strip {
    private(set) var order: [CGWindowID] = []
    private(set) var focus: CGWindowID?
    private(set) var scroll = 0
    // A window can still belong to this Space while missing from the visible list.
    // Keep its slot without reserving screen space or making it a navigation target.
    private var slots: [CGWindowID] = []
    private enum ScrollMode { case reveal, center, manual }
    private var scrollMode = ScrollMode.reveal
    private var focusCentering = Settings.FocusCentering.never
    private var singleWindow: CGWindowID?
    private var autoFill = false
    private var defaultStep = 0
    private var defaultWidth = 0
    private var widths: [CGWindowID: Int] = [:]

    private typealias Width = Settings.ColumnWidth
    private var preferences: [CGWindowID: Width] = [:]
    private var previousWidths: [CGWindowID: Width] = [:]
    private var viewport = 0
    private var gap = 0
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

    mutating func pan(by delta: Int, from position: Int? = nil, direct: Bool = false) {
        // Only successive wheel ticks accumulate against a pending destination.
        let origin = direct || scrollMode != .manual ? position ?? scroll : scroll
        scrollMode = .manual
        scroll = clampedPan(origin + delta)
    }

    /// Change focus only after the current column has left the viewport.
    /// Keep the user's scroll offset when macOS confirms the new focus.
    mutating func settleFocus(current: CGWindowID, viewport: Int, available: (CGWindowID) -> Bool) -> CGWindowID? {
        guard scrollMode == .manual, current == focus, let index = order.firstIndex(of: current) else { return nil }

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

    func requestedWidth(of id: CGWindowID) -> Int {
        if autoFill, id == singleWindow { return viewport }

        return min(viewport, preferences[id]?.points(viewport: viewport, gap: gap) ?? defaultWidth)
    }

    mutating func cycleWidth(of id: CGWindowID, increasing: Bool, settings: Settings) {
        guard order.contains(id) else { return }

        let choices = settings.preferredWidths.map(Width.preset)
        let current = requestedWidth(of: id)
        let next = increasing
            ? choices.first { $0.points(viewport: viewport, gap: gap) > current } ?? choices.first
            : choices.last { $0.points(viewport: viewport, gap: gap) < current } ?? choices.last
        guard let next else { return }

        autoFill = false
        preferences[id] = next
        widths[id] = requestedWidth(of: id)
        scrollMode = .reveal
    }

    func leftEdge(at index: Int, scrollOffset: Int) -> Int {
        offsets[index] - scrollOffset
    }

    @discardableResult
    mutating func arrange(
        _ visible: [CGWindowID],
        focused: CGWindowID?,
        revealFocus: Bool = false,
        viewport: Int,
        settings: Settings,
        drag: (id: CGWindowID, center: Int)? = nil,
        resize: Resize? = nil,
        constrainedWidth: (CGWindowID, Int) -> Int? = { _, _ in nil },
        initialWidth: (CGWindowID) -> Int? = { _ in nil },
        retainMissing: (CGWindowID) -> Bool = { _ in false }
    ) -> Strip {
        // The release scan can add or remove windows. Only share a divider
        // with the same visible neighbor from the previous layout.
        let initialLayout = order.isEmpty
        let divider = resize.flatMap { visibleNeighbor(for: $0) }

        // WindowServer reports front-to-back order, which changes whenever focus moves.
        let live = Set(visible)
        let (hadSlots, known) = syncSlots(visible, live: live, retainMissing: retainMissing)

        let anchor = resolveWidths(
            known: known, viewport: viewport, settings: settings,
            constrainedWidth: constrainedWidth, adoptWidths: !hadSlots, initialWidth: initialWidth
        )

        if let resize {
            let adjacent = neighbor(for: resize)
            adjustWidths(
                resize,
                neighbor: initialLayout || adjacent == divider ? adjacent : nil,
                constrainedWidth: constrainedWidth
            )
        }
        let nextFocus: CGWindowID? = if let drag, reorderDragged(drag, live: live, gap: settings.gap) {
            drag.id
        } else if let focused, live.contains(focused) {
            focused
        } else {
            focus.flatMap { live.contains($0) ? $0 : nil } ?? order.first
        }

        updateOffsets(gap: settings.gap)

        if let anchor, offsets.indices.contains(anchor) { scroll = offsets[anchor] }

        if focusCentering != settings.focusCentering {
            focusCentering = settings.focusCentering
            scrollMode = .reveal
        }

        // A preview can reaffirm a partially scrolled window. Ordinary polls
        // must preserve a manual pan, including focus changes made by settleFocus.
        if let nextFocus, nextFocus != focus || drag != nil || (revealFocus && focused == nextFocus) {
            select(nextFocus, from: scroll)
        } else {
            updateScroll()
        }
        return self
    }

    private mutating func syncSlots(
        _ visible: [CGWindowID], live: Set<CGWindowID>, retainMissing: (CGWindowID) -> Bool
    ) -> (hadSlots: Bool, known: Set<CGWindowID>) {
        let hadSlots = !slots.isEmpty
        slots.removeAll { !live.contains($0) && !retainMissing($0) }
        var known = Set(slots)
        var insertAt = hadSlots ? focus.flatMap { slots.firstIndex(of: $0) }.map { $0 + 1 } : nil
        for id in visible where known.insert(id).inserted {
            if let index = insertAt {
                slots.insert(id, at: index)
                insertAt = index + 1
            } else {
                slots.append(id)
            }
        }
        order = slots.filter(live.contains)
        return (hadSlots, known)
    }

    private mutating func reorderDragged(
        _ drag: (id: CGWindowID, center: Int), live: Set<CGWindowID>, gap: Int
    ) -> Bool {
        guard let from = order.firstIndex(of: drag.id) else { return false }

        order.remove(at: from)
        // Measure adjacent centers without the dragged window so that a
        // wider column crossing a narrower one cannot flip back on polling.
        let center = drag.center + scroll
        var start = width(of: drag.id) / 2
        let slot = order.firstIndex { id in
            let midpoint = start + (width(of: id) + gap) / 2
            start += width(of: id) + gap
            return center < midpoint
        }
        order.insert(drag.id, at: slot ?? order.endIndex)
        syncVisibleSlots(live: live)
        return true
    }

    private mutating func syncVisibleSlots(live: Set<CGWindowID>) {
        var visibleIndex = 0
        for index in slots.indices where live.contains(slots[index]) {
            slots[index] = order[visibleIndex]
            visibleIndex += 1
        }
    }

    func neighbor(for resize: Resize) -> CGWindowID? {
        guard let index = order.firstIndex(of: resize.id) else { return nil }

        let adjacent = index + (resize.edge == .left ? -1 : 1)
        return order.indices.contains(adjacent) ? order[adjacent] : nil
    }

    private mutating func resolveWidths(
        known: Set<CGWindowID>, viewport: Int, settings: Settings,
        constrainedWidth: (CGWindowID, Int) -> Int?,
        adoptWidths: Bool = false,
        initialWidth: (CGWindowID) -> Int? = { _ in nil }
    ) -> Int? {
        // A manual resize overrides automatic fill until the next single-window layout.
        let sole = settings.fillSingleWindow && order.count == 1 ? order.first : nil

        if sole != singleWindow {
            singleWindow = sole
            autoFill = sole != nil
        }

        let column = settings.columnWidth.points(viewport: viewport, gap: settings.gap)
        // Preserve the configured step on narrow displays while clamping each window.
        let step = column + settings.gap
        let changed = step != defaultStep || self.viewport != viewport || gap != settings.gap
        let anchor = changed ? offsets.indices.min { abs(offsets[$0] - scroll) < abs(offsets[$1] - scroll) } : nil
        self.viewport = viewport
        gap = settings.gap
        defaultWidth = min(viewport, column)
        defaultStep = step
        preferences = preferences.filter { known.contains($0.key) }
        previousWidths = previousWidths.filter { known.contains($0.key) }

        if adoptWidths {
            for id in order where preferences[id] == nil {
                guard let current = initialWidth(id),
                      abs(current - defaultWidth) > 8,
                      let preset = matchingPreset(for: current, choices: settings.preferredWidths)
                else { continue }

                // A previous session may have filled this window automatically.
                if autoFill, preset.points(viewport: viewport, gap: gap) == viewport { continue }
                preferences[id] = preset
            }
        }
        widths.removeAll(keepingCapacity: true)
        for id in order {
            let requested = requestedWidth(of: id)

            if let accepted = constrainedWidth(id, requested) {
                widths[id] = accepted
            } else if autoFill || preferences[id] != nil {
                widths[id] = requested
            }
        }
        return anchor
    }

    private func matchingPreset(for width: Int, choices: [Int]) -> Width? {
        choices
            .map(Width.preset)
            .map { ($0, abs($0.points(viewport: viewport, gap: gap) - width)) }
            .filter { $0.1 <= 8 }
            .min { $0.1 < $1.1 }?
            .0
    }

    private mutating func setFixedWidth(_ width: Int, for id: CGWindowID) {
        preferences[id] = .fixed(width)
        widths[id] = width
    }

    private mutating func adjustWidths(
        _ resize: Resize,
        neighbor: CGWindowID?,
        constrainedWidth: (CGWindowID, Int) -> Int?
    ) {
        guard order.contains(resize.id) else { return }

        autoFill = false
        let requested = min(viewport, max(64, resize.width))
        guard let neighbor else {
            setFixedWidth(requested, for: resize.id)
            return
        }

        // Use the absolute width from the native drag. Repeated polls of the
        // same mouse position must not apply the divider movement twice.
        let total = width(of: resize.id) + width(of: neighbor)
        let adjusted = max(total - viewport, min(requested, total - 64))
        let remaining = total - adjusted
        let accepted = constrainedWidth(neighbor, remaining) ?? remaining
        let proposed = min(viewport, max(64, total - accepted))
        setFixedWidth(constrainedWidth(resize.id, proposed) ?? proposed, for: resize.id)
        setFixedWidth(accepted, for: neighbor)
    }

    private func visibleNeighbor(for resize: Resize) -> CGWindowID? {
        guard let id = neighbor(for: resize), let index = order.firstIndex(of: id) else { return nil }

        let left = offsets[index] - scroll
        return left + width(of: id) > 0 && left < viewport ? id : nil
    }

    private mutating func updateOffsets(gap: Int) {
        offsets.removeAll(keepingCapacity: true)

        if order.count == 1, let only = order.first {
            offsets.append(max(0, (viewport - width(of: only)) / 2))
            end = 0
            return
        }

        var offset = 0
        for id in order {
            offsets.append(offset)
            offset += widths[id].map { $0 + gap } ?? defaultStep
        }
        end = max(0, (offsets.last ?? 0) + (order.last.map(width) ?? 0) - viewport)
    }
}

extension Strip {
    mutating func reconcileWidths(_ accepted: (CGWindowID, Int) -> Int?) -> Bool {
        var changed = false
        for id in order {
            guard let actual = accepted(id, requestedWidth(of: id)), actual != width(of: id) else { continue }

            widths[id] = actual
            changed = true
        }
        guard changed else { return false }

        updateOffsets(gap: gap)
        updateScroll()
        return true
    }

    func edge(first: Bool, available: (CGWindowID) -> Bool = { _ in true }) -> CGWindowID? {
        first ? order.first(where: available) : order.last(where: available)
    }

    @discardableResult
    mutating func move(_ id: CGWindowID, by delta: Int) -> Bool {
        guard delta != 0, let from = order.firstIndex(of: id) else { return false }

        let target = min(order.count - 1, max(0, from + delta))
        guard target != from else { return false }

        let live = Set(order)
        order.remove(at: from)
        order.insert(id, at: target)
        syncVisibleSlots(live: live)
        updateOffsets(gap: gap)
        select(id, from: scroll)
        return true
    }

    mutating func toggleFullWidth(of id: CGWindowID) {
        guard order.contains(id) else { return }

        let wasAutoFilled = autoFill
        autoFill = false

        if requestedWidth(of: id) >= viewport {
            preferences[id] = previousWidths.removeValue(forKey: id)
        } else if !wasAutoFilled {
            previousWidths[id] = preferences[id]
            preferences[id] = .preset(100)
        }
        widths[id] = requestedWidth(of: id)
        scrollMode = .reveal
    }
}

extension Strip {
    /// Retarget from the last drawn position when a shortcut interrupts a slide.
    mutating func select(_ id: CGWindowID, from position: Int) {
        guard let index = order.firstIndex(of: id) else { return }

        if id != focus || scrollMode == .manual {
            scrollMode = .reveal

            if focusCentering == .onOverflow, let focus, let previous = order.firstIndex(of: focus) {
                // A jump can span other columns, so include them and all gaps.
                let last = max(previous, index)
                let span = offsets[last] + width(of: order[last]) - offsets[min(previous, index)]

                if span > viewport { scrollMode = .center }
            }
        }
        focus = id
        scroll = position
        updateScroll()
    }

    mutating func center(_ id: CGWindowID) {
        guard order.contains(id) else { return }

        focus = id
        scrollMode = .center
        updateScroll()
    }

    private mutating func updateScroll() {
        guard let focus, let index = order.firstIndex(of: focus) else {
            focus = nil
            scroll = 0
            scrollMode = .reveal
            return
        }

        if scrollMode == .manual {
            scroll = clampedPan(scroll)

            if order.count == 1 || (end == 0 && focusCentering == .never) {
                scrollMode = .reveal
            }
        } else if scrollMode == .center || focusCentering == .always {
            scroll = centeredOffset(at: index)
        } else {
            let left = offsets[index]
            let room = viewport - width(of: focus)
            scroll = min(end, left, max(0, scroll, left - room))
        }
    }

    private func centeredOffset(at index: Int) -> Int {
        offsets[index] - max(0, viewport - width(of: order[index])) / 2
    }

    private func clampedPan(_ position: Int) -> Int {
        guard focusCentering != .never, order.count > 1 else { return min(end, max(0, position)) }

        return min(centeredOffset(at: order.count - 1), max(centeredOffset(at: 0), position))
    }
}

extension Strip {
    struct Snapshot: Codable, Equatable {
        struct Slot: Codable, Equatable {
            let id: CGWindowID
            let width: Settings.ColumnWidth?
            let previous: Settings.ColumnWidth?
        }

        let slots: [Slot]
        let focus: CGWindowID?
        let scroll: Int
    }

    var snapshot: Snapshot {
        Snapshot(slots: slots.map {
            Snapshot.Slot(id: $0, width: preferences[$0], previous: previousWidths[$0])
        }, focus: focus, scroll: scroll)
    }

    /// Only seed user choices. arrange recalculates geometry and reveals the actual focused window.
    init?(snapshot: Snapshot, matching ids: Set<CGWindowID>) {
        self.init()
        var seen = Set<CGWindowID>()
        for slot in snapshot.slots where ids.contains(slot.id) {
            guard seen.insert(slot.id).inserted else { return nil }

            slots.append(slot.id)
            preferences[slot.id] = slot.width?.validated
            previousWidths[slot.id] = slot.previous?.validated
        }
        guard !slots.isEmpty else { return nil }

        focus = snapshot.focus.flatMap { seen.contains($0) ? $0 : nil }
        scroll = max(0, snapshot.scroll)
    }
}

private extension Settings.ColumnWidth {
    var validated: Self? {
        switch self {
        case let .fixed(points): (1 ... 65536).contains(points) ? self : nil
        case let .preset(percent): (1 ... 100).contains(percent) ? self : nil
        }
    }
}
