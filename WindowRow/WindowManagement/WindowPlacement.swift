import ApplicationServices
import Foundation

/// WindowServer observations replace our estimates on every desktop scan.
struct WindowPlacement {
    private(set) var frame: CGRect
    var cornerRadius: Double?
    private var resize: ResizeAttempt?
    private var attemptedResize = false
    private var limits: [WidthObservation] = []

    private struct WidthObservation {
        let requested: CGFloat
        let accepted: CGFloat
        let retryAfter: TimeInterval
    }

    private struct ResizeAttempt {
        let target: CGSize
        let observed: CGSize
        let retryAfter: TimeInterval?
    }

    init(frame: CGRect) {
        self.frame = frame
    }

    enum FloatingConstraint: Equatable, Sendable {
        case fixedHeight
        case proportional(Double)
    }

    func floatingConstraint(forHeight targetHeight: CGFloat? = nil) -> FloatingConstraint? {
        guard let resize else { return nil }

        if let targetHeight, abs(resize.target.height - targetHeight) > 1 {
            return nil
        }

        // Allow terminal cell rounding. A fixed height must survive two
        // identical requests before we give up on filling the column.
        if resize.retryAfter != nil, frame.size == resize.observed {
            let fixed = abs(frame.height - resize.target.height) > max(32, resize.target.height * 0.05)
            return fixed ? .fixedHeight : nil
        }

        // Video windows can fill the height by deriving their width from it.
        // Require two distinct sizes on the same ratio, never a single width cap.
        let before = resize.observed
        guard before.height > 0, abs(frame.height - before.height) > 32,
              abs(frame.width - before.width) > 32,
              abs(frame.height - resize.target.height) <= 2,
              abs(frame.width - resize.target.width) > max(32, resize.target.width * 0.05)
        else { return nil }

        let proportionalWidth = frame.height * before.width / before.height
        guard abs(frame.width - proportionalWidth) <= 2 else { return nil }

        return .proportional(Double(before.width / before.height))
    }

    var needsSizeCheck: Bool {
        guard let resize else { return false }

        return attemptedResize || (resize.retryAfter == nil && frame.height != resize.target.height)
    }

    mutating func observe(_ actual: CGRect) {
        if actual.height != frame.height { limits.removeAll() }
        frame = actual
        defer { attemptedResize = false }

        // An app accepting a previously impossible width invalidates that bound.
        limits.removeAll {
            $0.requested > $0.accepted ? actual.width > $0.accepted : actual.width < $0.accepted
        }
        guard let resize else { return }

        if actual.size == resize.target {
            self.resize = nil
        } else if attemptedResize, let deadline = resize.retryAfter, actual.size == resize.observed,
                  actual.width != resize.target.width
        {
            limits.removeAll { $0.requested == resize.target.width }
            limits.append(WidthObservation(
                requested: resize.target.width, accepted: actual.width, retryAfter: deadline
            ))
        }
    }

    /// A single mismatch can be terminal cell rounding. Only infer a minimum
    /// or maximum when two different requests stop at the same width.
    func constrainedWidth(for requested: Int) -> Int? {
        let width = CGFloat(requested)
        for limit in limits {
            if limit.requested == width { return Int(limit.accepted.rounded()) }

            let growing = limit.requested > limit.accepted
            guard growing ? width > limit.accepted : width < limit.accepted else { continue }

            if limits.contains(where: {
                $0.accepted == limit.accepted && $0.requested != limit.requested
                    && ($0.requested > $0.accepted) == growing
            }) {
                return Int(limit.accepted.rounded())
            }
        }
        return nil
    }

    /// A successful write can be clamped or still in flight. Treat the readback
    /// like a scan so a new shortcut can immediately request another size.
    mutating func confirmResize(readFrame: () -> CGRect?) {
        guard attemptedResize, frame.size == resize?.target, let actual = readFrame() else { return }

        observe(actual)
    }

    mutating func recordPosition(_ point: CGPoint) {
        frame.origin = point
    }

    mutating func move(
        to target: CGRect,
        now: TimeInterval,
        setSize: (CGSize) -> AXError,
        setPosition: (CGPoint) -> AXError
    ) -> AXError {
        limits.removeAll { now >= $0.retryAfter || target.height != frame.height }
        var target = target

        if target.height == frame.height, let width = constrainedWidth(for: Int(target.width.rounded())) {
            target.size.width = CGFloat(width)
        }
        var result = AXError.success

        // Some apps limit the new width to the space right of their current origin.
        if target.width > frame.width, target.minX < frame.minX {
            let position = setPosition(target.origin)
            guard position == .success else { return position }

            recordPosition(target.origin)
        }

        // Animation frames can request a new width before the next scan.
        if frame.size != target.size, !attemptedResize || target.size != resize?.target {
            let repeated = resize?.target == target.size && resize?.observed == frame.size

            // Apps can report success but clamp the size. After two identical
            // requests, probe occasionally in case the constraint has changed.
            if !repeated || now >= (resize?.retryAfter ?? 0) {
                attemptedResize = true
                resize = ResizeAttempt(
                    target: target.size, observed: frame.size, retryAfter: repeated ? now + 10 : nil
                )
                result = setSize(target.size)

                if result == .cannotComplete {
                    resize = nil
                    return result
                }

                if result == .success {
                    frame.size = target.size
                }
            }
        }

        if frame.origin != target.origin, !Task.isCancelled {
            let position = setPosition(target.origin)

            if position == .success {
                recordPosition(target.origin)
            } else {
                return position
            }
        }
        return result
    }
}
