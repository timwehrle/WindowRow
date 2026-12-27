import QuartzCore
import Testing

@Test func `slide uses elapsed time and settles after dropped frames`() {
    var fast = Slide(at: 0)
    fast.aim(at: 800, now: 1, animated: true)
    var slow = fast
    for tick in 1 ... 10 { fast.advance(to: 1 + Double(tick) / 120) }
    slow.advance(to: 1 + 5.0 / 60)
    #expect(fast.position == slow.position)
    #expect((1 ..< 800).contains(fast.position))
    fast.advance(to: 1.4)
    #expect(fast.position == 800)
    #expect(!fast.moving)
}

@Test func `reversing mid slide preserves position and direct input takes over`() {
    var slide = Slide(at: 0)
    slide.aim(at: 600, now: 0, animated: true)
    slide.advance(to: 0.045)
    let halfway = slide.position
    slide.aim(at: 0, now: 0.045, animated: true)
    #expect(slide.position == halfway)
    slide.advance(to: 0.075)
    #expect(slide.position < halfway && slide.position > 0)
    slide.aim(at: 123, now: 0.08, animated: false)
    #expect(slide.position == 123)
    #expect(!slide.moving)
}

@MainActor
@Test func `scrolling requests 120 hz within display limits`() {
    let standard = WindowManager.frameRate(for: 60)
    #expect(standard.preferred == 60)
    #expect(standard.maximum == 60)
    let promotion = WindowManager.frameRate(for: 120)
    #expect(promotion.minimum == 120)
    #expect(promotion.preferred == 120)
    let faster = WindowManager.frameRate(for: 144)
    #expect(faster.preferred == 120)
    #expect(faster.maximum == 144)
}
