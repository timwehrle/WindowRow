import Testing
@testable import WindowRow

@Test func `always centers edge windows and adapts to confirmed widths`() {
    var strip = Strip()
    let settings = Settings(focusCentering: .always)
    strip.arrange([1, 2, 3], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.leftEdge(at: 0, scrollOffset: strip.scroll) == 256)

    strip.select(3, from: strip.scroll)
    #expect(strip.leftEdge(at: 2, scrollOffset: strip.scroll) == 256)
    _ = strip.reconcileWidths { id, _ in id == 3 ? 600 : nil }
    #expect(strip.leftEdge(at: 2, scrollOffset: strip.scroll) == 206)
}

@Test func `overflow centers jumps but keeps an exact fit visible`() {
    var strip = Strip()
    let settings = Settings(columnWidth: .fixed(500), focusCentering: .onOverflow)
    strip.arrange([1, 2, 3], focused: 1, viewport: 1012, settings: settings)
    strip.select(3, from: strip.scroll)
    strip.arrange([3, 1, 2], focused: 3, viewport: 1012, settings: settings)
    #expect(strip.leftEdge(at: 2, scrollOffset: strip.scroll) == 256)

    strip.select(2, from: strip.scroll)
    #expect(strip.leftEdge(at: 1, scrollOffset: strip.scroll) == 0)
    strip.arrange([1, 2, 3], focused: 1, viewport: 1010, settings: settings)
    #expect(strip.leftEdge(at: 0, scrollOffset: strip.scroll) == 255)
}

@Test func `free scrolling suspends automatic centering until focus changes`() {
    var strip = Strip()
    let settings = Settings(focusCentering: .always)
    strip.arrange([1, 2, 3], focused: 2, viewport: 1012, settings: settings)
    strip.pan(by: 100)
    strip.arrange([1, 2, 3], focused: 2, viewport: 1012, settings: settings)
    #expect(strip.leftEdge(at: 1, scrollOffset: strip.scroll) == 156)

    strip.arrange([1, 2, 3], focused: 1, viewport: 1012, settings: settings)
    #expect(strip.leftEdge(at: 0, scrollOffset: strip.scroll) == 256)
}
