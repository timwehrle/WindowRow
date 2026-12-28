import AppKit
import Testing

@Test func `focus border accepts custom styling alongside layout settings`() throws {
    #expect(Settings().focus.style == .border)
    #expect(try Settings.parse("focus.style = 'native'").focus.style == .native)
    let settings = try Settings.parse("""
    [focus]
    style = "border"
    width = 1.5
    radius = 16
    opacity = 0.65
    duration = 0
    [layout]
    gap = 8
    """)
    #expect(settings.focus.width == 1.5)
    #expect(settings.focus.radius == 16)
    #expect(settings.focus.opacity == 0.65)
    #expect(settings.focus.duration == 0)
    #expect(settings.gap == 8)
}

@Test func `old dimming settings load without making the ring nearly invisible`() throws {
    let settings = try Settings.parse("[focus]\nstyle='depth'\nintensity=0.06")
    #expect(settings.focus.style == .border)
    #expect(settings.focus.opacity == Settings.Focus().opacity)
}

@Test func `invalid focus border settings fail`() {
    for value in [
        "style='unknown'",
        "color=red", "color='#FF00'", "color='#X00000'", "radius='round'",
        "width=0", "width=7", "opacity=-1",
        "radius=-1", "radius=65",
        "opacity=1.1",
        "width=nan",
        "duration=-1",
        "duration=2001",
        "duration=1\nduration=2",
        "[focus]"
    ] {
        #expect(throws: (any Error).self) { try Settings.parse("[focus]\n" + value) }
    }
}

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
