import ApplicationServices
import Foundation
import QuartzCore

/// WindowServer observations replace our estimates on every desktop scan.
struct WindowPlacement {
    /// Optimistic geometry for the next write. Only a WindowServer sample
    /// advances observedFrame, even when AX acknowledges a write immediately.
    private(set) var frame: CGRect
    private(set) var observedFrame: CGRect
    private(set) var settlingUntil: TimeInterval?
    var cornerRadius: Double?
    private var resize: ResizeAttempt?
    private var attemptedResize = false
    private var pendingWidth: WidthObservation?
    private var viewportHeight: CGFloat?
    private var limits: [WidthObservation] = []

    private struct WidthObservation {
        let requested: CGFloat
        let accepted: CGFloat
    }

    private struct ResizeAttempt {
        let target: CGSize
        let observed: CGSize
        let retryAfter: TimeInterval?
    }

    init(frame: CGRect, settlingFrom start: TimeInterval? = nil) {
        self.frame = frame
        observedFrame = frame
        settlingUntil = start.map { $0 + 0.35 }
    }

    func initialWidth(in area: CGRect) -> Int? {
        guard observedFrame.height >= area.height - 16 else { return nil }

        return min(Int(area.width), Int(observedFrame.width.rounded()))
    }

    enum FloatingConstraint: Equatable, Sendable {
        case fixedHeight
        case proportional(Double)
    }

    func floatingConstraint(forHeight targetHeight: CGFloat? = nil) -> FloatingConstraint? {
        guard settlingUntil == nil, let resize else { return nil }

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

    mutating func observe(_ actual: CGRect, now: TimeInterval = CACurrentMediaTime()) {
        observedFrame = actual

        if let deadline = settlingUntil, now >= deadline {
            // A failed resize during restoration must not count as evidence
            // for floating or suppress the first managed resize for ten seconds.
            settlingUntil = nil
            resize = nil
            attemptedResize = false
        }
        updateEstimate(actual)
    }

    private mutating func updateEstimate(_ actual: CGRect) {
        frame = actual
        defer { attemptedResize = false }

        // An app accepting a previously impossible width invalidates that bound.
        limits.removeAll {
            $0.requested > $0.accepted ? actual.width > $0.accepted : actual.width < $0.accepted
        }

        if let pendingWidth {
            // Validate an unchanged AX reply against the next WindowServer sample.
            if pendingWidth.accepted == actual.width {
                remember(pendingWidth)
            }
            self.pendingWidth = nil
        }
        guard let resize else { return }

        if actual.size == resize.target {
            self.resize = nil
        } else if settlingUntil == nil, attemptedResize, resize.retryAfter != nil, actual.size == resize.observed,
                  actual.width != resize.target.width
        {
            remember(WidthObservation(requested: resize.target.width, accepted: actual.width))
        }
    }

    private mutating func remember(_ observation: WidthObservation) {
        limits.removeAll { $0.requested == observation.requested }
        limits.append(observation)
    }

    func layoutWidth(for requested: Int, height: CGFloat?) -> Int? {
        if viewportHeight == height, let pendingWidth, pendingWidth.requested == CGFloat(requested) {
            return Int(pendingWidth.accepted.rounded())
        }
        return constrainedWidth(for: requested, height: height)
    }

    /// A single mismatch can be terminal cell rounding. Only infer a minimum
    /// or maximum when two different requests stop at the same width.
    func constrainedWidth(for requested: Int, height: CGFloat? = nil) -> Int? {
        if let height, height != viewportHeight { return nil }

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

    /// A changed width is usable immediately. An unchanged response may be an
    /// asynchronous app that hasn't processed the request yet.
    mutating func readBackSize(_ size: CGSize, final: Bool) {
        guard attemptedResize, let resize, size.width > 0, size.height > 0 else { return }

        updateEstimate(CGRect(origin: frame.origin, size: size))

        guard settlingUntil == nil, final, size.width != resize.target.width else { return }

        let mismatch = WidthObservation(requested: resize.target.width, accepted: size.width)

        if size.width == resize.observed.width {
            pendingWidth = mismatch
        } else {
            remember(mismatch)
        }
    }

    /// While an app is clamping consecutive animation steps, keep the next
    /// column against the last accepted edge. A reversal can move away freely.
    func spacingWidth(for step: Int) -> Int {
        guard let resize, !attemptedResize else { return step }

        let accepted = Int(frame.width.rounded())

        if resize.target.width > frame.width + 1 { return min(step, accepted) }

        if resize.target.width < frame.width - 1 { return max(step, accepted) }
        return step
    }

    func resolvedSize(_ size: CGSize) -> CGSize {
        var result = size

        if let width = constrainedWidth(for: Int(size.width.rounded()), height: size.height) {
            result.width = CGFloat(width)
        }

        if let resize, resize.retryAfter != nil, resize.observed == frame.size,
           size.height == resize.target.height, result.width == frame.width
        {
            result.height = frame.height
        }
        return result
    }

    func needsInitialSize(for size: CGSize, current: CGSize) -> Bool {
        current != size && resize?.target != size
    }

    /// Verify only the last visible slide position. Some apps acknowledge the
    /// write while still reporting the prior frame. Bound correction to one write.
    mutating func movePosition(
        to point: CGPoint, verify: Bool,
        setPosition: (CGPoint) -> AXError, readPosition: () -> CGPoint?
    ) -> AXError {
        guard frame.origin != point else { return .success }

        let result = setPosition(point)
        guard result == .success else { return result }

        frame.origin = point
        guard verify else { return .success }

        return verifyOrigin(point, setPosition: setPosition, readPosition: readPosition)
    }

    mutating func verifyOrigin(
        _ point: CGPoint, setPosition: (CGPoint) -> AXError, readPosition: () -> CGPoint?
    ) -> AXError {
        guard !Task.isCancelled, let actual = readPosition(),
              abs(actual.x - point.x) >= 1 || abs(actual.y - point.y) >= 1 else { return .success }

        let correction = setPosition(point)

        if correction != .success { frame.origin = actual }
        return correction
    }

    mutating func recordPosition(_ point: CGPoint) {
        frame.origin = point
    }

    mutating func move(
        to target: CGRect,
        now: TimeInterval,
        setSize: (CGSize) -> AXError,
        setPosition: (CGPoint) -> AXError,
        readSize: (() -> CGSize?)? = nil
    ) -> AXError {
        if viewportHeight != target.height {
            limits.removeAll()
            pendingWidth = nil
            viewportHeight = target.height
        }
        var target = target
        target.size = resolvedSize(target.size)
        var result = AXError.success
        var resized = false

        // Some apps clamp the new size to the space available from their current origin.
        let needsPreMove = (target.width > frame.width && target.minX < frame.minX)
            || (target.height > frame.height && target.minY < frame.minY)

        if needsPreMove {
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
                pendingWidth = nil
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
                    resized = true
                    frame.size = target.size
                }
            }
        }

        var movedAfterResize = false

        if frame.origin != target.origin, !Task.isCancelled {
            let position = setPosition(target.origin)

            if position == .success {
                recordPosition(target.origin)
                movedAfterResize = true
            } else {
                return position
            }
        }

        // A resize performed before moving (e.g., across displays or right/down)
        // can be clamped to the old display bounds. Re-apply once at the destination.
        if resized, movedAfterResize, !Task.isCancelled,
           let actual = readSize?(),
           abs(actual.width - target.size.width) >= 1 || abs(actual.height - target.size.height) >= 1
        {
            let retry = setSize(target.size)

            if retry == .cannotComplete {
                resize = nil
                return retry
            }

            if retry != .success {
                frame.size = actual
            }
        }
        return result
    }
}
