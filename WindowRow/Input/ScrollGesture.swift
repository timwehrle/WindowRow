import CoreGraphics

struct ScrollGesture {
    struct Sample {
        let precise: Bool
        let x: Int
        let y: Int
        let began: Bool
        let timestamp: CGEventTimestamp

        init?(_ event: CGEvent) {
            guard event.type == .scrollWheel,
                  event.flags.intersection([.maskAlternate, .maskControl, .maskCommand, .maskShift])
                  == .maskAlternate
            else { return nil }

            precise = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            x = Int(
                event.getIntegerValueField(
                    precise ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2
                )
            )
            y = Int(
                event.getIntegerValueField(
                    precise ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1
                )
            )
            began = event.getIntegerValueField(.scrollWheelEventScrollPhase) & 1 != 0
            timestamp = event.timestamp
        }
    }

    private var horizontal: Bool?
    private var lastTime: CGEventTimestamp = 0

    mutating func delta(_ sample: Sample) -> Int {
        let dominant = abs(sample.x) > abs(sample.y)
        guard sample.precise else {
            horizontal = nil
            return -60 * (dominant ? sample.x : sample.y)
        }

        // A diagonal swipe can change dominant axis (and direction) mid-frame.
        // Keep the first axis through momentum. Some devices omit phase events.
        if sample.began || sample.timestamp &- lastTime > 150_000_000 {
            horizontal = nil
        }
        lastTime = sample.timestamp

        if horizontal == nil, sample.x != 0 || sample.y != 0 {
            horizontal = dominant
        }
        return horizontal == true ? -sample.x : -sample.y
    }
}
