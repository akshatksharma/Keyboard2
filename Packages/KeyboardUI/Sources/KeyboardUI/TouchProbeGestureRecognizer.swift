import KeyboardCore
import QuartzCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Purely passive window-level gesture recognizer that observes every UITouch
/// entering our window (both inside KeyboardInputView and in the surrounding
/// bottom chin / top margin) BEFORE UIView.touchesBegan delivery.
/// Never delays, cancels, or blocks any touch or sibling recognizer.
@MainActor
final class TouchProbeGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private struct TrackedProbeTouch {
        let beganTimestamp: TimeInterval
        let probeWallTime: TimeInterval
        let hitViewDescription: String
        let majorRadius: CGFloat
        let allTouchesCount: Int
        var deliveredToGrid: Bool = false
    }

    private let traceRecorder: TouchTraceRecorder
    private weak var keyboardInputView: UIView?
    private weak var gridCoordinateView: UIView?
    private var tracked: [ObjectIdentifier: TrackedProbeTouch] = [:]
    private var deliveredToGridIDs: Set<ObjectIdentifier> = []

    /// Vertical margin above/below KeyboardInputView to still capture misses (e.g., bottom chin below spacebar)
    /// while ignoring unrelated controls at the top of the screen in Live Preview.
    private let captureVerticalMargin: CGFloat = 64

    init(
        traceRecorder: TouchTraceRecorder,
        keyboardInputView: UIView,
        gridCoordinateView: UIView
    ) {
        self.traceRecorder = traceRecorder
        self.keyboardInputView = keyboardInputView
        self.gridCoordinateView = gridCoordinateView
        super.init(target: nil, action: nil)

        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    func attach(to targetView: UIView) {
        if view === targetView { return }
        view?.removeGestureRecognizer(self)
        targetView.addGestureRecognizer(self)
    }

    func detach() {
        view?.removeGestureRecognizer(self)
        tracked.removeAll(keepingCapacity: true)
        deliveredToGridIDs.removeAll(keepingCapacity: true)
    }

    /// Called by KeyboardGridView's touch handler to confirm delivery and measure any
    /// gesture-gate delay between probe arrival and grid delivery.
    func markDeliveredToGrid(touchID: ObjectIdentifier) -> Double? {
        deliveredToGridIDs.insert(touchID)
        guard var entry = tracked[touchID] else { return 0 }
        entry.deliveredToGrid = true
        tracked[touchID] = entry
        return max(0, (CACurrentMediaTime() - entry.probeWallTime) * 1000.0)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let nowWall = CACurrentMediaTime()
        let allCount = event.allTouches?.count ?? touches.count

        for uiTouch in touches {
            let id = ObjectIdentifier(uiTouch)
            var entry = TrackedProbeTouch(
                beganTimestamp: uiTouch.timestamp,
                probeWallTime: nowWall,
                hitViewDescription: Self.describeView(uiTouch.view),
                majorRadius: uiTouch.majorRadius,
                allTouchesCount: allCount
            )
            if deliveredToGridIDs.contains(id) {
                entry.deliveredToGrid = true
            }
            tracked[id] = entry
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, endKind: "ended")
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, endKind: "cancelled")
    }

    override func reset() {
        super.reset()
        tracked.removeAll(keepingCapacity: true)
        deliveredToGridIDs.removeAll(keepingCapacity: true)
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

    // MARK: - Hierarchy Inspection Helpers

    static func describeAncestorRecognizers(from startView: UIView) -> [String] {
        var result: [String] = []
        var current: UIView? = startView
        while let view = current {
            if let recognizers = view.gestureRecognizers {
                let ownerName = String(describing: type(of: view))
                for gr in recognizers {
                    if gr is TouchProbeGestureRecognizer { continue }
                    let grName = String(describing: type(of: gr))
                    let dB = gr.delaysTouchesBegan ? 1 : 0
                    let dE = gr.delaysTouchesEnded ? 1 : 0
                    let cV = gr.cancelsTouchesInView ? 1 : 0
                    let en = gr.isEnabled ? 1 : 0
                    result.append("\(ownerName):\(grName)(dB=\(dB),dE=\(dE),cV=\(cV),en=\(en))")
                }
            }
            current = view.superview
        }
        return result
    }

    static func describeMultiTouchChain(from startView: UIView) -> String {
        var parts: [String] = []
        var current: UIView? = startView
        var depth = 0
        while let view = current, depth < 6 {
            let name = String(describing: type(of: view))
            parts.append("\(name)(mt=\(view.isMultipleTouchEnabled ? 1 : 0))")
            current = view.superview
            depth += 1
        }
        return parts.joined(separator: " -> ")
    }

    static func describeView(_ view: UIView?) -> String {
        guard let view else { return "nil" }
        let typeName = String(describing: type(of: view))
        if let button = view as? UIButton {
            let label = button.currentTitle ?? button.accessibilityLabel
            if let label, !label.isEmpty {
                return "\(typeName)(\(label))"
            }
        }
        return typeName
    }

    // MARK: - Private

    private func finish(_ touches: Set<UITouch>, endKind: String) {
        for uiTouch in touches {
            let id = ObjectIdentifier(uiTouch)
            let wasDelivered = deliveredToGridIDs.remove(id) != nil
            guard let entry = tracked.removeValue(forKey: id) else { continue }

            guard !entry.deliveredToGrid && !wasDelivered else { continue }

            // Ignore touches far outside the keyboard area (e.g., top navigation/buttons in Live Preview).
            if let inputView = keyboardInputView {
                let pointInInput = uiTouch.location(in: inputView)
                let captureRect = inputView.bounds.insetBy(dx: -24, dy: -captureVerticalMargin)
                guard captureRect.contains(pointInInput) else {
                    traceRecorder.releaseTouchNumber(for: id)
                    continue
                }
            }

            let point = gridCoordinateView.map { uiTouch.location(in: $0) } ?? uiTouch.location(in: view)
            let zone = classifyZone(pointInGrid: point)
            let dwellMs = max(0, (uiTouch.timestamp - entry.beganTimestamp) * 1000.0)
            let lagMs = max(0, (entry.probeWallTime - entry.beganTimestamp) * 1000.0)
            let detail = String(
                format: "zone=%@ view=%@ end=%@ dwell=%.1fms lag=%.1fms r=%.1f all=%d",
                zone,
                entry.hitViewDescription,
                endKind,
                dwellMs,
                lagMs,
                entry.majorRadius,
                entry.allTouchesCount
            )
            traceRecorder.record(
                kind: .probeOnly,
                touchID: id,
                timestamp: entry.beganTimestamp,
                point: point,
                detail: detail
            )
            traceRecorder.releaseTouchNumber(for: id)
        }

        if tracked.isEmpty {
            state = .failed
        }
    }

    private func classifyZone(pointInGrid: CGPoint) -> String {
        guard let grid = gridCoordinateView else { return "unknown" }
        let gridBounds = grid.bounds
        if pointInGrid.y > gridBounds.maxY {
            return String(format: "below_grid(+%.0fpt)", pointInGrid.y - gridBounds.maxY)
        }
        if pointInGrid.y < 0 {
            if let inputView = keyboardInputView {
                let accessoryHeight = grid.frame.minY - inputView.bounds.minY
                if -pointInGrid.y <= accessoryHeight {
                    return "accessory_bar"
                }
                return String(format: "above_bar(-%.0fpt)", -pointInGrid.y - accessoryHeight)
            }
            return String(format: "above_grid(%.0fpt)", pointInGrid.y)
        }
        if pointInGrid.x < 0 || pointInGrid.x > gridBounds.maxX {
            return "side_margin"
        }
        return "inside_grid"
    }
}
