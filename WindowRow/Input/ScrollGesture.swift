import CoreGraphics

struct ScrollGesture {
    struct Sample {
        let precise: Bool
        let x: Int
        let y: Int
        let phase: Int64
        let momentum: Bool
        let timestamp: CGEventTimestamp

        init?(_ event: CGEvent, modifier: ScrollModifier = .option) {
            guard event.type == .scrollWheel,
                  let required = modifier.flags,
                  event.flags.intersection([.maskAlternate, .maskControl, .maskCommand, .maskShift])
                  == required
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
            phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
            timestamp = event.timestamp
        }
    }

    private var horizontal: Bool?
    private var lastTime: CGEventTimestamp = 0

    private var lastWheelStep: (direction: Int, time: CGEventTimestamp)?
    private var distance = 0
    private var stepped = false

    mutating func focusStep(_ sample: Sample) -> Int {
        guard !sample.momentum else { return 0 }

        let amount = delta(sample)

        if !sample.precise {
            let direction = amount.signum()
            guard direction != 0 else { return 0 }

            // Give the window slide 180 ms to finish. Reversals respond immediately.
            if let lastWheelStep, direction == lastWheelStep.direction,
               sample.timestamp &- lastWheelStep.time < 180_000_000
            {
                return 0
            }
            lastWheelStep = (direction, sample.timestamp)
            return direction
        }
        guard !stepped else { return 0 }

        // Ignore small movements when fingers first touch the trackpad.
        distance += amount
        guard abs(distance) >= 24 else { return 0 }

        stepped = true
        return distance.signum()
    }

    mutating func delta(_ sample: Sample) -> Int {
        let dominant = abs(sample.x) > abs(sample.y)
        guard sample.precise else {
            horizontal = nil
            return -60 * (dominant ? sample.x : sample.y)
        }

        // A diagonal swipe can change dominant axis (and direction) mid-frame.
        // Keep the first axis through momentum. Some devices omit phase events.
        if sample.phase & 1 != 0 || (sample.phase == 0 && sample.timestamp &- lastTime > 150_000_000) {
            horizontal = nil
            distance = 0
            stepped = false
        }
        lastTime = sample.timestamp

        if horizontal == nil, sample.x != 0 || sample.y != 0 {
            horizontal = dominant
        }
        return horizontal == true ? -sample.x : -sample.y
    }
}
