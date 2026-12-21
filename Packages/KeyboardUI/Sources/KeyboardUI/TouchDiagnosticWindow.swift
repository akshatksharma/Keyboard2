import KeyboardCore
import QuartzCore
import UIKit

/// Window-level raw UIEvent observer for Keyboard2App diagnostics.
/// Sees every UITouch entering UIWindow.sendEvent(_:) BEFORE hitTest and UIGestureRecognizer dispatch,
/// eliminating any blind spot between iOS BackBoardd and our views.
@MainActor
public final class TouchWindowMonitor {
    public struct RawTouchEvent: Sendable {
        public let touchID: ObjectIdentifier
        public let timestamp: TimeInterval
        public let wallTime: TimeInterval
        public let pointInTarget: CGPoint
        public let majorRadius: CGFloat
        public let hasView: Bool
        public let viewDescription: String
        public let coalescedCount: Int
    }

    public static let shared = TouchWindowMonitor()

    private weak var targetView: UIView?
    private weak var traceRecorder: TouchTraceRecorder?
    private var onRawBegan: ((RawTouchEvent) -> Void)?
    private var seenBeganIDs: Set<ObjectIdentifier> = []

    private init() {}

    public func attach(
        targetView: UIView,
        traceRecorder: TouchTraceRecorder? = nil,
        onRawBegan: ((RawTouchEvent) -> Void)? = nil
    ) {
        self.targetView = targetView
        self.traceRecorder = traceRecorder
        self.onRawBegan = onRawBegan
        self.seenBeganIDs.removeAll(keepingCapacity: true)
    }

    public func detach(targetView: UIView) {
        guard self.targetView === targetView else { return }
        self.targetView = nil
        self.traceRecorder = nil
        self.onRawBegan = nil
        self.seenBeganIDs.removeAll(keepingCapacity: true)
    }

    fileprivate func observe(_ event: UIEvent, in window: UIWindow) {
        guard event.type == .touches, let allTouches = event.allTouches, let targetView else { return }
        guard targetView.window === window else { return }

        let nowWall = CACurrentMediaTime()
        let captureRect = targetView.bounds.insetBy(dx: -16, dy: -24)

        for touch in allTouches {
            let id = ObjectIdentifier(touch)
            switch touch.phase {
            case .began:
                guard seenBeganIDs.insert(id).inserted else { continue }
                let pointInTarget = touch.location(in: targetView)
                guard captureRect.contains(pointInTarget) else { continue }

                let hasView = touch.view != nil
                traceRecorder?.recordWindowBegan(hasView: hasView)

                if let onRawBegan {
                    let raw = RawTouchEvent(
                        touchID: id,
                        timestamp: touch.timestamp,
                        wallTime: nowWall,
                        pointInTarget: pointInTarget,
                        majorRadius: touch.majorRadius,
                        hasView: hasView,
                        viewDescription: TouchProbeGestureRecognizer.describeView(touch.view),
                        coalescedCount: event.coalescedTouches(for: touch)?.count ?? 1
                    )
                    onRawBegan(raw)
                }

            case .ended, .cancelled:
                seenBeganIDs.remove(id)

            default:
                break
            }
        }
    }
}

/// UIWindow subclass used in Keyboard2App to capture raw UIEvent touches in sendEvent(_:).
public final class TouchDiagnosticWindow: UIWindow {
    public override func sendEvent(_ event: UIEvent) {
        TouchWindowMonitor.shared.observe(event, in: self)
        super.sendEvent(event)
    }
}
