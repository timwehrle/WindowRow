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
        let retryAfter: TimeInterval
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

    /// AX success can still mean the app clamped its size. Keep the retry
    /// history intact until the next scan, even if the readback is delayed.
    mutating func confirmResize(readFrame: () -> CGRect?) {
        guard attemptedResize, frame.size == resize?.target, let actual = readFrame() else { return }

        frame = actual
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

        if frame.size != target.size, !attemptedResize {
            let repeated = resize?.target == target.size && resize?.observed == frame.size

            // Apps can report success but clamp the size. After two identical
            // requests, probe occasionally in case the constraint has changed.
            if !repeated || now >= (resize?.retryAfter ?? 0) {
                attemptedResize = true
                resize = ResizeAttempt(
                    target: target.size, observed: frame.size, retryAfter: repeated ? now + 10 : now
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
