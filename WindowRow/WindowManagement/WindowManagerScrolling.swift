import AppKit
import os
import QuartzCore

extension WindowManager {
    func scroll(at point: CGPoint, sample: ScrollGesture.Sample) -> Bool {
        guard state == .running, transition == .none, drag == nil,
              let display = areas.first(where: { $0.value.bounds.contains(point) })?.key
        else { return false }

        if !settings.freeScrolling {
            let step = gesture.focusStep(sample)

            if step != 0 {
                perform(.focus(step), on: display)
            }
            return true
        }

        let amount = gesture.delta(sample)
        guard amount != 0 else { return true }

        // The last frame requests a fresh scan. Yield an in-progress poll
        // before it makes more synchronous AX queries ahead of the gesture.
        if worker?.interruptible == true {
            worker?.task.cancel()
            worker = nil
            pending = nil
        }
        focusLookup?.cancel()
        focusLookup = nil
        deltas[display, default: 0] += amount

        if sample.precise {
            direct.insert(display)
        }
        scrolled = display
        lastScroll = CACurrentMediaTime()
        focusPanel.clear()
        startFrames(on: display)
        return true
    }

    static func frameRate(for maximumFPS: Int) -> CAFrameRateRange {
        // Let faster fixed-refresh displays choose a supported cadence above 120.
        let maximum = Float(maximumFPS)
        let target = min(120, maximum)
        return CAFrameRateRange(minimum: target, maximum: maximum, preferred: target)
    }

    func startFrames(on display: CGDirectDisplayID) {
        guard displayLink == nil,
              let screen = NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.main
        else { return }

        let link = screen.displayLink(target: self, selector: #selector(drawFrame(_:)))
        link.preferredFrameRateRange = Self.frameRate(for: screen.maximumFramesPerSecond)
        displayLink = link
        link.add(to: .main, forMode: .common)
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
        frameTask = Task { [weak self, desktop, deltas, direct] in
            let frame = await desktop.advance(
                deltas: deltas,
                direct: direct,
                frameStart: frameStart,
                time: time,
                animated: animated
            )
            guard let self, !Task.isCancelled else { return }

            frameTask = nil

            if let ring = frame.ring, ring != focusPanel.requested { focusPanel.apply(ring, settings: settings.focus) }
            guard !frame.moving, self.deltas.isEmpty, navigation == nil, time - lastScroll > 0.1 else { return }

            displayLink?.invalidate()
            displayLink = nil

            if frame.ring != focusPanel.requested { focusPanel.apply(frame.ring, settings: settings.focus) }
            settleNavigation()
        }
        deltas.removeAll()
        direct.removeAll()
    }
}
