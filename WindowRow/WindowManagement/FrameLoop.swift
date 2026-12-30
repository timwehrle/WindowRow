import AppKit
import os
import QuartzCore

/// Owns the active CADisplayLink and pending scroll gesture deltas on the main actor.
@MainActor
final class FrameLoop {
    struct ScrollState {
        var gesture = ScrollGesture()
        var scrolled: CGDirectDisplayID?
        var deltas: [CGDirectDisplayID: Int] = [:]
        var direct: Set<CGDirectDisplayID> = []
        var lastScroll = 0.0
    }

    private var needsReconciliation = false
    private var displayLink: CADisplayLink?
    private var frameTask: Task<Void, Never>?
    private var scroll = ScrollState()

    private let desktop: Desktop
    private let canSettle: () -> Bool
    private let onFrame: (FocusRing?) -> Void
    private let onSettled: (Bool) -> Void

    init(
        desktop: Desktop,
        canSettle: @escaping () -> Bool,
        onFrame: @escaping (FocusRing?) -> Void,
        onSettled: @escaping (Bool) -> Void
    ) {
        self.desktop = desktop
        self.canSettle = canSettle
        self.onFrame = onFrame
        self.onSettled = onSettled
    }

    var isRunning: Bool { displayLink != nil }
    var isScrolling: Bool { scroll.scrolled != nil && displayLink != nil }
    var settledScrollDisplay: CGDirectDisplayID? { displayLink == nil ? scroll.scrolled : nil }

    func focusStep(_ sample: ScrollGesture.Sample) -> Int {
        scroll.gesture.focusStep(sample)
    }

    func scrollDelta(_ sample: ScrollGesture.Sample) -> Int {
        scroll.gesture.delta(sample)
    }

    func enqueueScroll(amount: Int, on display: CGDirectDisplayID, direct: Bool) {
        scroll.deltas[display, default: 0] += amount

        if direct {
            scroll.direct.insert(display)
        }
        scroll.scrolled = display
        scroll.lastScroll = CACurrentMediaTime()
        start(on: display)
    }

    func start(on display: CGDirectDisplayID, reconcile: Bool = true) {
        // A scan can enqueue static writes. Automatically scanning after each
        // such batch would spin indefinitely if an app refuses a position.
        needsReconciliation = needsReconciliation || reconcile
        guard displayLink == nil else { return }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.main else {
            // A display can disappear after a batch is submitted.
            cancel()
            return
        }

        let link = screen.displayLink(target: self, selector: #selector(drawFrame(_:)))
        link.preferredFrameRateRange = screen.preferredFrameRateRange
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    func clearScrollTarget() {
        scroll.scrolled = nil
        scroll.lastScroll = 0
    }

    func clearScrolledDisplay() {
        scroll.scrolled = nil
    }

    func clearPendingDeltas() {
        scroll.deltas.removeAll()
        scroll.direct.removeAll()
    }

    func resetScrolling() {
        scroll = ScrollState()
    }

    func consumeScrolledDisplay(_ display: CGDirectDisplayID?) -> Bool {
        guard let display, display == scroll.scrolled, displayLink == nil else { return false }

        scroll.scrolled = nil
        return true
    }

    func cancel() {
        needsReconciliation = false
        Task { [desktop] in await desktop.finishMotion(cancelled: true) }
        displayLink?.invalidate()
        displayLink = nil
        frameTask?.cancel()
        frameTask = nil
        scroll = ScrollState()
    }

    @objc private func drawFrame(_ link: CADisplayLink) {
        // Coalesce input while Desktop prepares the next batch of frame targets.
        guard frameTask == nil else {
            performance.emitEvent("Skipped display tick")
            return
        }

        let frameStart = link.timestamp
        let time = link.targetTimestamp
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let deltas = scroll.deltas
        let direct = scroll.direct
        scroll.deltas.removeAll()
        scroll.direct.removeAll()

        frameTask = Task { [weak self, desktop] in
            let frame = await desktop.advance(
                deltas: deltas,
                direct: direct,
                frameStart: frameStart,
                time: time,
                animated: animated
            )
            guard let self, !Task.isCancelled else { return }

            frameTask = nil
            onFrame(frame.ring)
            guard !frame.moving, scroll.deltas.isEmpty, canSettle(), time - scroll.lastScroll > 0.1 else { return }

            displayLink?.invalidate()
            displayLink = nil

            let reconcile = needsReconciliation
            needsReconciliation = false
            onSettled(reconcile)
            await desktop.finishMotion(cancelled: false)
        }
    }
}
