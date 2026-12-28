import ApplicationServices
import Foundation

/// WindowServer observations replace our estimates on every desktop scan.
struct WindowPlacement {
    private(set) var frame: CGRect
    var cornerRadius: Double?
    private var resize: ResizeAttempt?
    private var attemptedResize = false

    private struct ResizeAttempt {
        let target: CGSize
        let observed: CGSize
        let retryAfter: TimeInterval?
    }

    init(frame: CGRect) {
        self.frame = frame
    }

    mutating func observe(_ actual: CGRect) {
        frame = actual
        attemptedResize = false

        if actual.size == resize?.target {
            resize = nil
        }
    }

    /// Reserve the accepted width only once repeated writes have entered backoff.
    /// A late response or a different requested width invalidates the constraint.
    func constrainedWidth(for requested: Int) -> Int? {
        guard let resize, resize.retryAfter != nil, resize.target.width == CGFloat(requested),
              resize.observed == frame.size, frame.width != resize.target.width else { return nil }

        return Int(frame.width.rounded())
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
