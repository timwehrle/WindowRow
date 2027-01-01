import AppKit
import os
import Testing
@testable import WindowRow

@Test func `overlays use the primary screen origin for displays above and left`() {
    let frame = CGRect(x: -800, y: -600, width: 500, height: 400)
    let ring = FocusRing(id: 1, frame: frame)
    #expect(ring.panelFrame(screenTop: 900, width: 2) == CGRect(x: -802, y: 1098, width: 504, height: 404))
}

@Test func `automatic corners follow the window while manual radii take precedence`() throws {
    var ring = FocusRing(id: 1, frame: .zero, windowRadius: 16)
    let automatic = try Settings.parse("focus.radius = 'auto'").focus
    #expect(ring.outerRadius(automatic) == 18)
    ring.windowRadius = 0
    #expect(ring.outerRadius(automatic) == 0)
    #expect(try ring.outerRadius(Settings.parse("focus.radius = 12").focus) == 14)
    ring.windowRadius = nil
    #expect(ring.outerRadius(automatic) == FocusRing.fallbackRadius + automatic.width)
}

@Test func `custom focus colors survive comments and picker conversion`() throws {
    let settings = try Settings.parse("[focus]\ncolor = '#09aBff' # blue")
    #expect(settings.focus.color == Settings.Focus.RGB(red: 9, green: 171, blue: 255))
    #expect(try Settings.parse(settings.serialized()) == settings)
    var focus = Settings.Focus()
    #expect(focus.color == nil)
    focus.setColor(settings.focus.borderColor)
    #expect(focus.color == settings.focus.color)
}

@Test func `Mission Control waits for consecutive final frames after a position-only move`() async {
    let target = CGRect(x: 6, y: 36, width: 900, height: 900)
    let previous = target.offsetBy(dx: 800, dy: 0)
    let ring = FocusRing(id: 42, frame: target)
    let samples = OSAllocatedUnfairLock<[CGRect?]>(initialState: [
        previous, previous, target, nil, target, previous, target, target
    ])
    let ready = await ring.confirmedFrame { id in
        #expect(id == 42)
        return samples.withLock { frames in
            frames.isEmpty ? nil : frames.removeFirst()
        }
    }
    #expect(ready == target)
    #expect(samples.withLock { $0.isEmpty })
}

@MainActor
@Test func `clearing focus cancels a pending Mission Control border`() {
    let panel = FocusPanel()
    let ring = FocusRing(id: 42, frame: CGRect(x: 6, y: 36, width: 900, height: 900))
    var settings = Settings.Focus()
    settings.style = .border
    panel.beginTransition()
    panel.apply(ring, settings: settings)
    #expect(panel.current == nil)
    #expect(panel.requested == ring)
    let next = FocusRing(id: 43, frame: ring.frame)
    panel.apply(next, settings: settings)
    #expect(panel.requested == next)
    #expect(panel.current == nil)
    panel.clear()
    #expect(panel.requested == nil)
}

@Test func `border follows the accepted size after a Space switch`() async {
    let target = CGRect(x: 6, y: 36, width: 1200, height: 900)
    let actual = CGRect(x: 7, y: 36, width: 900, height: 899)
    let ring = FocusRing(id: 42, frame: target)
    let frame = await ring.confirmedFrame { _ in actual }
    #expect(frame == actual)
}

@Test func `confirmation falls back to the last observed origin after a timeout`() async {
    let target = CGRect(x: 6, y: 36, width: 1200, height: 900)
    let actual = target.offsetBy(dx: 20, dy: 0)
    let ring = FocusRing(id: 42, frame: target)
    let frame = await ring.confirmedFrame { _ in actual }
    #expect(frame == actual)
}
