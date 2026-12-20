import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Dedicated multi-touch gesture recognizer that drives KeyboardTouchController directly.
///
/// Running key touch ingestion inside a UIGestureRecognizer rather than UIView.touchesBegan/Ended
/// bypasses `delaysTouchesBegan` and `delaysTouchesEnded` on ancestor system recognizers
/// (such as `_UIHostedWindow`'s `_UISystemGestureGateGestureRecognizer` and
/// `_UIHomeAffordanceGateGestureRecognizer`), eliminating the ~140-170ms edge-key freeze.
@MainActor
final class KeyboardTouchGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouchesBegan: ((Set<UITouch>, UIEvent) -> Void)?
    var onTouchesMoved: ((Set<UITouch>, UIEvent) -> Void)?
    var onTouchesEnded: ((Set<UITouch>, UIEvent) -> Void)?
    var onTouchesCancelled: ((Set<UITouch>, UIEvent) -> Void)?

    private var liveTouchIDs: Set<ObjectIdentifier> = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            liveTouchIDs.insert(ObjectIdentifier(touch))
        }
        if state == .possible {
            state = .began
        } else if state == .began || state == .changed {
            state = .changed
        }
        onTouchesBegan?(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed {
            state = .changed
        }
        onTouchesMoved?(touches, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            liveTouchIDs.remove(ObjectIdentifier(touch))
        }
        onTouchesEnded?(touches, event)
        if liveTouchIDs.isEmpty {
            state = (state == .began || state == .changed) ? .ended : .failed
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            liveTouchIDs.remove(ObjectIdentifier(touch))
        }
        onTouchesCancelled?(touches, event)
        if liveTouchIDs.isEmpty {
            state = (state == .began || state == .changed) ? .cancelled : .failed
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    func cancelTracking() {
        liveTouchIDs.removeAll(keepingCapacity: true)
        if state == .began || state == .changed {
            state = .cancelled
        }
    }

    override func reset() {
        super.reset()
        liveTouchIDs.removeAll(keepingCapacity: true)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}
