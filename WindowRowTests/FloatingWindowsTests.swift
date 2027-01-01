import ApplicationServices
import Testing
@testable import WindowRow

private func desktopWindows() -> WindowInventory {
    var visible = WindowInventory([])
    visible.owners = [1: 11, 2: 12, 3: 12]
    visible.existing = Set(visible.owners.keys)
    return visible
}

@Test func `floating closes the gap and retiling restores the same window and width`() {
    var floating = FloatingWindows()
    var strip = Strip()
    let visible = desktopWindows()
    func arrange(toggle: CGWindowID? = nil) {
        let groups = floating.tiledGroups(
            [1: [1, 2, 3]], visible: visible, rules: [:], toggle: toggle, placements: [:]
        )
        strip.arrange(
            groups[1] ?? [], focused: 2, viewport: 1000, settings: Settings(),
            retainMissing: visible.existing.contains
        )
    }

    arrange()
    strip.cycleWidth(of: 2, increasing: true, settings: Settings())
    let width = strip.requestedWidth(of: 2)
    arrange(toggle: 2)
    arrange()
    #expect(strip.order == [1, 3])
    #expect(strip.neighbor(of: 1, steps: 1) == 3)
    #expect(strip.leftEdge(at: 1, scrollOffset: 0) == strip.width(of: 1) + Settings().gap)
    arrange(toggle: 2)
    #expect(strip.order == [1, 2, 3])
    #expect(strip.focus == 2)
    #expect(strip.width(of: 2) == width)
}

@Test func `manual overrides stay local and expire on rule changes closure or owner replacement`() {
    var floating = FloatingWindows()
    var visible = desktopWindows()
    func tiled(_ rule: Settings.ApplicationRule?, toggle: CGWindowID? = nil) -> [CGWindowID] {
        floating.tiledGroups(
            [1: [1, 2, 3]], visible: visible, rules: rule.map { [12: $0] } ?? [:],
            toggle: toggle, placements: [:]
        )[1] ?? []
    }
    #expect(tiled(.float) == [1])
    #expect(tiled(.float, toggle: 2) == [1, 2])
    #expect(tiled(.tile) == [1, 2, 3])
    #expect(tiled(.tile, toggle: 2) == [1, 3])
    #expect(tiled(nil) == [1, 2, 3])
    #expect(tiled(nil, toggle: 2) == [1, 3])
    visible.owners[2] = 15
    #expect(tiled(nil) == [1, 2, 3])
    #expect(tiled(nil, toggle: 2) == [1, 3])
    visible.owners[2] = nil
    _ = tiled(nil)
    visible.owners[2] = 15
    #expect(tiled(nil) == [1, 3])
    visible.existing.remove(2)
    visible.owners[2] = nil
    _ = tiled(nil)
    visible.existing.insert(2)
    visible.owners[2] = 15
    #expect(tiled(nil) == [1, 2, 3])
}

@Test func `only repeated substantial height rejections float a window`() {
    let target = CGRect(x: 0, y: 0, width: 800, height: 1200)
    for height: CGFloat in [900, 1184, 1200] {
        let actual = CGRect(x: 0, y: 0, width: 600, height: height)
        var placement = WindowPlacement(frame: actual)
        var floating = FloatingWindows()
        func tiled(rule: Settings.ApplicationRule? = nil) -> Bool {
            let groups = floating.tiledGroups(
                [1: [1]], visible: desktopWindows(), rules: rule.map { [11: $0] } ?? [:],
                toggle: nil, placements: [1: placement]
            )
            return groups[1] == [1]
        }
        for step in 1 ... 2 {
            _ = placement.move(
                to: target, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success }
            )
            #expect(placement.needsSizeCheck)
            placement.observe(actual)
            #expect(tiled() == (step == 1 || height >= 1184))
        }
        #expect(tiled(rule: .tile))
    }
}

@Test func `a proportional resize is distinct from a maximum width or a delayed resize`() {
    let target = CGRect(x: 0, y: 0, width: 960, height: 1206)
    let accepted = CGRect(x: 0, y: 0, width: 804, height: 1206)
    for width: CGFloat in [600, 700, 804] {
        let start = CGRect(x: 0, y: 0, width: width, height: 900)
        var placement = WindowPlacement(frame: start)
        _ = placement.move(
            to: target, now: 0, setSize: { _ in .success }, setPosition: { _ in .success }
        )
        placement.confirmResize { start }
        #expect(placement.floatingConstraint() == nil)
        placement.observe(accepted)
        let expected: WindowPlacement.FloatingConstraint? = width == 600
            ? .proportional(Double(600) / Double(900)) : nil
        #expect(placement.floatingConstraint() == expected)
        placement.observe(target)
        #expect(placement.floatingConstraint() == nil)
    }
}

@Test func `automatic floating clears when viewport height changes and never floats parked windows`() {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let fullscreenArea = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 12, width: 1488, height: 958))
    let desktopArea = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 44, width: 1488, height: 850))
    let onScreen = CGRect(x: 12, y: 44, width: 738, height: 850)
    let parked = CGRect(x: bounds.maxX - 1, y: 44, width: 738, height: 850)

    var onScreenPlacement = WindowPlacement(frame: onScreen)
    var parkedPlacement = WindowPlacement(frame: parked)
    let staleTarget = CGRect(x: 12, y: 12, width: 738, height: 958)
    for step in 1 ... 2 {
        _ = onScreenPlacement.move(
            to: staleTarget, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success }
        )
        onScreenPlacement.observe(onScreen)
        _ = parkedPlacement.move(
            to: staleTarget, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success }
        )
        parkedPlacement.observe(parked)
    }

    var floating = FloatingWindows()
    let visible = desktopWindows()
    let placements: [CGWindowID: WindowPlacement] = [1: onScreenPlacement, 2: parkedPlacement]

    // Parked window is never auto-floated; on-screen window auto-floats against the stale viewport.
    let stale = floating.tiledGroups(
        [1: [1, 2]], visible: visible, rules: [:], toggle: nil,
        placements: placements, screens: [1: fullscreenArea]
    )
    #expect(stale[1] == [2])

    // Once the desktop viewport settles, the automatic override clears and retiles window 1.
    let settled = floating.tiledGroups(
        [1: [1, 2]], visible: visible, rules: [:], toggle: nil,
        placements: placements, screens: [1: desktopArea]
    )
    #expect(settled[1] == [1, 2])

    // A manual toggle stays floating even when the viewport height changes.
    let manual = floating.tiledGroups(
        [1: [1, 2]], visible: visible, rules: [:], toggle: 1,
        placements: placements, screens: [1: desktopArea]
    )
    #expect(manual[1] == [2])
    let afterChange = floating.tiledGroups(
        [1: [1, 2]], visible: visible, rules: [:], toggle: nil,
        placements: placements, screens: [1: fullscreenArea]
    )
    #expect(afterChange[1] == [2])
}

@Test func `returning from a scaled preview restores tiling without a viewport change`() {
    let full = CGRect(x: 6, y: 36, width: 2548, height: 1398)
    let preview = CGRect(x: 240, y: 145, width: 2070, height: 1136)
    let screen = DisplayArea(bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), viewport: full)
    var placement = WindowPlacement(frame: preview)
    var floating = FloatingWindows()
    func tiled() -> Bool {
        floating.tiledGroups(
            [1: [1]], visible: desktopWindows(), rules: [:], toggle: nil,
            placements: [1: placement], screens: [1: screen]
        )[1] == [1]
    }
    for step in 1 ... 2 {
        _ = placement.move(
            to: full, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success }
        )
        placement.observe(preview)
    }
    #expect(!tiled())
    placement.observe(full)
    #expect(tiled())
}

@Test func `automatic floating survives a Space round trip when placements are discarded`() {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let desktop = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 44, width: 1488, height: 850))
    let small = CGRect(x: 100, y: 100, width: 400, height: 300)
    let target = CGRect(x: 12, y: 44, width: 738, height: 850)
    var placement = WindowPlacement(frame: small)
    for step in 1 ... 2 {
        _ = placement.move(
            to: target, now: Double(step), setSize: { _ in .success }, setPosition: { _ in .success }
        )
        placement.observe(small)
    }

    var floating = FloatingWindows()
    let visible = desktopWindows()
    let learned = floating.tiledGroups(
        [1: [1]], visible: visible, rules: [:], toggle: nil,
        placements: [1: placement], screens: [1: desktop]
    )
    #expect(learned[1]?.isEmpty == true)

    // Returning from another Space starts with a fresh placement (no resize history yet).
    let fresh = WindowPlacement(frame: small)
    let afterReturn = floating.tiledGroups(
        [1: [1]], visible: visible, rules: [:], toggle: nil,
        placements: [1: fresh], screens: [1: desktop]
    )
    #expect(afterReturn[1]?.isEmpty == true)
}

@Test func `proportional floating survives a Space round trip even when filling viewport height`() {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let desktop = DisplayArea(bounds: bounds, viewport: CGRect(x: 12, y: 44, width: 1488, height: 850))
    let start = CGRect(x: 100, y: 100, width: 425, height: 425)
    let target = CGRect(x: 12, y: 44, width: 738, height: 850)
    let accepted = CGRect(x: 12, y: 44, width: 850, height: 850)

    var placement = WindowPlacement(frame: start)
    _ = placement.move(
        to: target, now: 0, setSize: { _ in .success }, setPosition: { _ in .success }
    )
    placement.observe(accepted)

    var floating = FloatingWindows()
    let visible = desktopWindows()
    let learned = floating.tiledGroups(
        [1: [1]], visible: visible, rules: [:], toggle: nil,
        placements: [1: placement], screens: [1: desktop]
    )
    #expect(learned[1]?.isEmpty == true)

    // Returning from another Space with a fresh full-height placement keeps it floating.
    let fresh = WindowPlacement(frame: accepted)
    let afterReturn = floating.tiledGroups(
        [1: [1]], visible: visible, rules: [:], toggle: nil,
        placements: [1: fresh], screens: [1: desktop]
    )
    #expect(afterReturn[1]?.isEmpty == true)

    // Adopting dimensions that contradict the learned aspect ratio restores tiling.
    let resized = WindowPlacement(frame: CGRect(x: 12, y: 44, width: 1200, height: 850))
    let retiled = floating.tiledGroups(
        [1: [1]], visible: visible, rules: [:], toggle: nil,
        placements: [1: resized], screens: [1: desktop]
    )
    #expect(retiled[1] == [1])
}
