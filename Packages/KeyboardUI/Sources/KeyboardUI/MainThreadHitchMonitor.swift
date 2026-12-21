import KeyboardCore
import QuartzCore
import UIKit

/// Lightweight CADisplayLink-backed monitor that detects main-thread frame hitches
/// (regardless of whether they originate in our code, UIKit, CoreAnimation, or XPC).
@MainActor
final class MainThreadHitchMonitor {
    private let traceRecorder: TouchTraceRecorder
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    init(traceRecorder: TouchTraceRecorder) {
        self.traceRecorder = traceRecorder
    }

    func start() {
        guard displayLink == nil else { return }
        lastTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    @objc private func handleFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastTimestamp = now }

        guard lastTimestamp > 0 else { return }
        let frameMs = (now - lastTimestamp) * 1000.0
        // Ignore app-background or keyboard-hidden gaps > 1 second.
        guard frameMs > 0, frameMs < 1000.0 else { return }

        let targetFrameMs = max(4.0, (link.targetTimestamp - now) * 1000.0)
        traceRecorder.recordFrameSample(
            frameMs: frameMs,
            targetFrameMs: targetFrameMs,
            timestamp: now
        )
    }
}
