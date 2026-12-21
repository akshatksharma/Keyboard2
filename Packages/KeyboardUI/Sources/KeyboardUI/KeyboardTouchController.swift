import KeyboardCore
import OSLog
import QuartzCore
import UIKit

@MainActor
protocol KeyboardTouchControllerDelegate: AnyObject {
    var currentAttributes: [KeyboardKeyLayoutAttributes] { get }
    var gridBounds: CGRect { get }
    func markTouchDeliveredToGrid(_ touchID: ObjectIdentifier, timestamp: TimeInterval, pointInGrid: CGPoint) -> Double?
    func setKeyPressed(_ keyID: KeyID, pressed: Bool)
    func showCallout(for attributes: KeyboardKeyLayoutAttributes)
    func hideCallout()
    func showVariants(for attributes: KeyboardKeyLayoutAttributes, options: [String])
    func updateVariantSelection(at pointInGrid: CGPoint) -> Bool
    func hideVariants() -> String?
}

/// Multi-touch interaction controller supporting universal rollover typing,
/// hold-Shift+letter, immediate plane switching, backspace repeat,
/// spacebar trackpad scrubbing, long-press variants, and touch diagnostics tracing.
@MainActor
final class KeyboardTouchController {
    private enum Mode {
        case normal
        case alreadyCommitted
        case backspaceRepeating
        case variants
        case trackpad(lastStepX: CGFloat)
    }

    private final class ActiveTouch {
        var attributes: KeyboardKeyLayoutAttributes
        let startPoint: CGPoint
        let startTimestamp: TimeInterval
        var mode: Mode = .normal
        var consumedAsModifier: Bool = false
        var longPressTask: Task<Void, Never>?

        init(attributes: KeyboardKeyLayoutAttributes, startPoint: CGPoint, startTimestamp: TimeInterval) {
            self.attributes = attributes
            self.startPoint = startPoint
            self.startTimestamp = startTimestamp
        }
    }

    private static let logger = Logger(
        subsystem: "com.akshatksharma.keyboard2",
        category: "touch"
    )

    private let controller: KeyboardController
    private let feedback: KeyboardFeedbackGenerator
    private let traceRecorder: TouchTraceRecorder
    private weak var delegate: (any KeyboardTouchControllerDelegate)?
    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]
    private var flushedTouchIDs: Set<ObjectIdentifier> = []
    private var loggedGhostTouchIDs: Set<ObjectIdentifier> = []

    /// Diagnostic A/B flags (configurable in Live Preview).
    var commitOnTouchDown: Bool = false
    var showsCallouts: Bool = true

    private let trackpadStepPoints: CGFloat = 9.0
    /// Minimum thumb travel (in points) AND dwell time before retargeting a character key.
    /// Fast taps (<160ms) naturally pre-travel toward the next key in the last ~10ms of lift-off;
    /// requiring deliberate dwell prevents corrupting correct taps (e.g. l->k, a->s, u->h).
    private let slideHysteresisPoints: CGFloat = 14.0
    private let slideMinDwellSeconds: TimeInterval = 0.16

    init(
        controller: KeyboardController,
        feedback: KeyboardFeedbackGenerator,
        traceRecorder: TouchTraceRecorder,
        delegate: any KeyboardTouchControllerDelegate
    ) {
        self.controller = controller
        self.feedback = feedback
        self.traceRecorder = traceRecorder
        self.delegate = delegate
    }

    func cancelAllTouches() {
        for (id, touch) in activeTouches {
            touch.longPressTask?.cancel()
            delegate?.setKeyPressed(touch.attributes.key.id, pressed: false)
            traceRecorder.releaseTouchNumber(for: id)
        }
        for id in flushedTouchIDs {
            traceRecorder.releaseTouchNumber(for: id)
        }
        activeTouches.removeAll()
        flushedTouchIDs.removeAll()
        loggedGhostTouchIDs.removeAll()
        controller.endBackspaceRepeat()
        controller.setTrackpadActive(false)
        delegate?.hideCallout()
        _ = delegate?.hideVariants()
    }

    func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let signpost = KeyboardSignpost.signposter.beginInterval("TouchDown")
        defer { KeyboardSignpost.signposter.endInterval("TouchDown", signpost) }

        // Prevent pending synchronous @MainActor UITextChecker work from firing mid-keypress.
        controller.cancelPendingSuggestions()

        // Sort by hardware timestamp so two thumbs landing in the same 120Hz frame preserve order.
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }
        let nowWall = CACurrentMediaTime()
        let allCount = event?.allTouches?.count ?? touches.count
        let batchCount = touches.count

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            let wasTopOvershoot = point.y < 0
            let lagMs = max(0, (nowWall - uiTouch.timestamp) * 1000.0)
            let gateDelayMs = delegate?.markTouchDeliveredToGrid(id, timestamp: uiTouch.timestamp, pointInGrid: point)
            let coalescedCount = event?.coalescedTouches(for: uiTouch)?.count ?? 1

            traceRecorder.recordDeliveryLag(lagMs)
            if let gateDelayMs {
                traceRecorder.recordGateDelay(gateDelayMs)
            }

            guard let hit = hitTest(point) else {
                let boundsDesc = delegate.map { "\(Int($0.gridBounds.width))x\(Int($0.gridBounds.height))" } ?? "nil"
                traceRecorder.record(
                    kind: .downMiss,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    detail: "bounds=\(boundsDesc) lag=\(String(format: "%.1f", lagMs))ms r=\(String(format: "%.1f", uiTouch.majorRadius))"
                )
                Self.logger.debug("DOWN_MISS at (\(point.x, format: .fixed(precision: 1)), \(point.y, format: .fixed(precision: 1)))")
                continue
            }

            // Globe is owned by the native UIButton overlay for handleInputModeList(from:with:).
            if hit.key.action == .globe { continue }

            // Flush any earlier pending character/symbol/space touch BEFORE processing this key,
            // so fast two-thumb typing (e.g. letter->Space, Space->letter, letter->Return, letter->123)
            // preserves exact keystroke order and never drops keys.
            if hit.key.action != .shift {
                flushPendingTouches(before: hit.key, timestamp: uiTouch.timestamp)
            }

            let active = ActiveTouch(attributes: hit, startPoint: point, startTimestamp: uiTouch.timestamp)
            activeTouches[id] = active

            var parts: [String] = ["active=\(activeTouches.count)"]
            if uiTouch.majorRadius > 0 {
                parts.append(String(format: "r=%.1f", uiTouch.majorRadius))
            }
            if lagMs >= 10.0 {
                parts.append(String(format: "lag=%.1fms", lagMs))
            }
            if let gateDelayMs, gateDelayMs >= 2.0 {
                parts.append(String(format: "gate=%.1fms", gateDelayMs))
            }
            if allCount > 1 {
                parts.append("all=\(allCount)")
            }
            if batchCount > 1 {
                parts.append("batch=\(batchCount)")
            }
            if coalescedCount > 1 {
                parts.append("coal=\(coalescedCount)")
            }
            if wasTopOvershoot {
                parts.append("top_overshoot")
            }

            traceRecorder.record(
                kind: .down,
                touchID: id,
                timestamp: uiTouch.timestamp,
                point: point,
                keyID: hit.key.id,
                detail: parts.joined(separator: " ")
            )

            delegate?.setKeyPressed(hit.key.id, pressed: true)

            let feedbackSignpost = KeyboardSignpost.signposter.beginInterval("Feedback")
            let feedbackStart = CACurrentMediaTime()
            feedback.keyPressed()
            let feedbackMs = (CACurrentMediaTime() - feedbackStart) * 1000.0
            KeyboardSignpost.signposter.endInterval("Feedback", feedbackSignpost)
            traceRecorder.recordLatency(
                category: .feedback,
                durationMs: feedbackMs,
                timestamp: uiTouch.timestamp,
                detail: hit.key.id.rawValue
            )

            switch hit.key.action {
            case .backspace:
                // Delete immediately on touch-down for snappy feel, then accelerate while held.
                active.mode = .backspaceRepeating
                let commitStart = CACurrentMediaTime()
                controller.deleteBackward(byWord: false)
                let commitMs = (CACurrentMediaTime() - commitStart) * 1000.0
                traceRecorder.recordLatency(
                    category: .commit,
                    durationMs: commitMs,
                    timestamp: uiTouch.timestamp,
                    detail: hit.key.id.rawValue
                )
                traceRecorder.record(
                    kind: .mode,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: hit.key.id,
                    detail: "backspace_down",
                    isCommit: true
                )
                controller.beginBackspaceRepeat { [weak self] in
                    self?.feedback.keyPressed()
                }

            case .planeSwitch:
                // Switch planes immediately on touch-down so two-thumb `123` + symbol/number works cleanly.
                active.mode = .alreadyCommitted
                commitTimed(hit.key, timestamp: uiTouch.timestamp)
                traceRecorder.record(
                    kind: .planeSwitch,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: hit.key.id,
                    detail: "to=\(controller.plane.rawValue)"
                )

            case .space:
                if commitOnTouchDown {
                    active.mode = .alreadyCommitted
                    commitTimed(hit.key, timestamp: uiTouch.timestamp)
                } else {
                    scheduleSpacebarTrackpad(for: id, startX: point.x)
                }

            case .character, .symbol:
                if showsCallouts {
                    delegate?.showCallout(for: hit)
                }
                if commitOnTouchDown {
                    active.mode = .alreadyCommitted
                    commitTimed(hit.key, timestamp: uiTouch.timestamp)
                } else if !hit.key.variants.isEmpty {
                    scheduleVariantsPopup(for: id)
                }

            case .shift, .return, .globe:
                break
            }
        }

        inspectForGhostTouches(in: event, view: view)
    }

    func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            guard let active = activeTouches[id] else { continue }
            let point = uiTouch.location(in: view)

            switch active.mode {
            case .alreadyCommitted:
                break

            case let .trackpad(lastStepX):
                let deltaX = point.x - lastStepX
                let steps = Int((deltaX / trackpadStepPoints).rounded(.towardZero))
                if steps != 0 {
                    let consumedX = lastStepX + (CGFloat(steps) * trackpadStepPoints)
                    active.mode = .trackpad(lastStepX: consumedX)
                    controller.adjustCursor(by: steps)
                    feedback.selectionChanged()
                }

            case .variants:
                if delegate?.updateVariantSelection(at: point) == true {
                    feedback.selectionChanged()
                }

            case .backspaceRepeating:
                // Stop repeating if finger slides completely off the backspace key.
                if !active.attributes.hitFrame.insetBy(dx: -16, dy: -16).contains(point) {
                    controller.endBackspaceRepeat()
                    delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                    active.mode = .alreadyCommitted
                }

            case .normal:
                // Lock modifier, spacebar, and return keys against accidental slide-off during fast typing.
                switch active.attributes.key.action {
                case .shift, .space, .return, .planeSwitch, .globe, .backspace:
                    continue
                case .character, .symbol:
                    break
                }

                // Require deliberate hold (>=160ms) AND travel before retargeting so fast-tap thumb
                // lift-off pre-travel toward the next key never corrupts the tapped character.
                let dwell = uiTouch.timestamp - active.startTimestamp
                guard dwell >= slideMinDwellSeconds else { continue }
                let travel = hypot(point.x - active.startPoint.x, point.y - active.startPoint.y)
                guard travel >= slideHysteresisPoints else { continue }

                guard let newHit = hitTest(point), newHit.key.isCharacterInput else { continue }
                guard newHit.key.id != active.attributes.key.id else { continue }

                active.longPressTask?.cancel()
                active.longPressTask = nil

                let previousID = active.attributes.key.id
                delegate?.setKeyPressed(previousID, pressed: false)
                active.attributes = newHit
                delegate?.setKeyPressed(newHit.key.id, pressed: true)

                traceRecorder.record(
                    kind: .slide,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: newHit.key.id,
                    detail: "from=\(previousID.rawValue) dist=\(String(format: "%.1f", travel)) dwell=\(String(format: "%.0f", dwell * 1000))ms"
                )

                if newHit.key.supportsCallout && showsCallouts {
                    delegate?.showCallout(for: newHit)
                    if !newHit.key.variants.isEmpty {
                        scheduleVariantsPopup(for: id)
                    }
                } else {
                    delegate?.hideCallout()
                }
            }
        }
    }

    func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let signpost = KeyboardSignpost.signposter.beginInterval("TouchUp")
        defer { KeyboardSignpost.signposter.endInterval("TouchUp", signpost) }

        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }
        let nowWall = CACurrentMediaTime()
        let allCount = event?.allTouches?.count ?? touches.count

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            loggedGhostTouchIDs.remove(id)

            guard let active = activeTouches.removeValue(forKey: id) else {
                if flushedTouchIDs.remove(id) != nil {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        detail: "already_flushed"
                    )
                } else {
                    let lagMs = max(0, (nowWall - uiTouch.timestamp) * 1000.0)
                    traceRecorder.record(
                        kind: .orphanUp,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        detail: String(
                            format: "end=ended r=%.1f lag=%.1fms all=%d",
                            uiTouch.majorRadius,
                            lagMs,
                            allCount
                        )
                    )
                }
                traceRecorder.releaseTouchNumber(for: id)
                continue
            }

            traceRecorder.recordDwell(max(0, (uiTouch.timestamp - active.startTimestamp) * 1000.0))
            active.longPressTask?.cancel()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            switch active.mode {
            case .alreadyCommitted:
                delegate?.hideCallout()
                traceRecorder.record(
                    kind: .up,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: active.attributes.key.id,
                    detail: "already_committed"
                )

            case .backspaceRepeating:
                controller.endBackspaceRepeat()
                traceRecorder.record(
                    kind: .up,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: active.attributes.key.id,
                    detail: "end_backspace"
                )

            case .trackpad:
                controller.setTrackpadActive(false)
                traceRecorder.record(
                    kind: .up,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: active.attributes.key.id,
                    detail: "end_trackpad"
                )

            case .variants:
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    commitTimed(active.attributes.key, overrideText: chosen, timestamp: uiTouch.timestamp)
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "commit_variant=\(chosen)",
                        isCommit: true
                    )
                }

            case .normal:
                delegate?.hideCallout()
                if active.attributes.key.action == .shift && active.consumedAsModifier {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "shift_chord_release"
                    )
                } else {
                    commitTimed(active.attributes.key, timestamp: uiTouch.timestamp)
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "commit",
                        isCommit: true
                    )
                }
            }

            traceRecorder.releaseTouchNumber(for: id)
        }

        inspectForGhostTouches(in: event, view: view)
    }

    func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }
        let nowWall = CACurrentMediaTime()
        let allCount = event?.allTouches?.count ?? touches.count

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            loggedGhostTouchIDs.remove(id)

            guard let active = activeTouches.removeValue(forKey: id) else {
                if flushedTouchIDs.remove(id) == nil {
                    let lagMs = max(0, (nowWall - uiTouch.timestamp) * 1000.0)
                    traceRecorder.record(
                        kind: .orphanUp,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        detail: String(
                            format: "end=cancelled r=%.1f lag=%.1fms all=%d",
                            uiTouch.majorRadius,
                            lagMs,
                            allCount
                        )
                    )
                }
                traceRecorder.releaseTouchNumber(for: id)
                continue
            }

            active.longPressTask?.cancel()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            traceRecorder.record(
                kind: .cancel,
                touchID: id,
                timestamp: uiTouch.timestamp,
                point: point,
                keyID: active.attributes.key.id,
                detail: "DROPPED mode=\(String(describing: active.mode))"
            )
            Self.logger.warning("CANCELLED touch on \(active.attributes.key.id.rawValue, privacy: .public) at (\(point.x, format: .fixed(precision: 1)), \(point.y, format: .fixed(precision: 1)))")

            switch active.mode {
            case .backspaceRepeating:
                controller.endBackspaceRepeat()
            case .trackpad:
                controller.setTrackpadActive(false)
            case .variants:
                _ = delegate?.hideVariants()
                delegate?.hideCallout()
            case .normal, .alreadyCommitted:
                delegate?.hideCallout()
            }

            traceRecorder.releaseTouchNumber(for: id)
        }
    }

    // MARK: - Private Helpers

    private func commitTimed(_ key: KeyboardKey, overrideText: String? = nil, timestamp: TimeInterval) {
        let signpost = KeyboardSignpost.signposter.beginInterval("Commit")
        let start = CACurrentMediaTime()
        controller.commit(key, overrideText: overrideText)
        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("Commit", signpost)
        traceRecorder.recordLatency(
            category: .commit,
            durationMs: durationMs,
            timestamp: timestamp,
            detail: key.id.rawValue
        )
    }

    private func inspectForGhostTouches(in event: UIEvent?, view: UIView) {
        guard let allTouches = event?.allTouches else { return }
        for uiTouch in allTouches {
            let phase = uiTouch.phase
            guard phase == .began || phase == .moved || phase == .stationary else { continue }
            let id = ObjectIdentifier(uiTouch)
            guard activeTouches[id] == nil, !flushedTouchIDs.contains(id), !loggedGhostTouchIDs.contains(id) else {
                continue
            }
            loggedGhostTouchIDs.insert(id)
            let point = uiTouch.location(in: view)
            let phaseName: String = switch phase {
            case .began: "began"
            case .moved: "moved"
            case .stationary: "stationary"
            default: "other"
            }
            traceRecorder.record(
                kind: .ghostTouch,
                touchID: id,
                timestamp: uiTouch.timestamp,
                point: point,
                detail: "phase=\(phaseName) view=\(TouchProbeGestureRecognizer.describeView(uiTouch.view)) r=\(String(format: "%.1f", uiTouch.majorRadius))"
            )
        }
    }

    private func hitTest(_ point: CGPoint) -> KeyboardKeyLayoutAttributes? {
        guard let attributes = delegate?.currentAttributes, !attributes.isEmpty else { return nil }
        // Clamp slight upward overshoot (from empty accessory bar passthrough) onto top-row keys.
        let clampedY = (point.y < 0 && point.y >= -18) ? 0 : point.y
        let effectivePoint = CGPoint(x: point.x, y: clampedY)
        return attributes.first { $0.hitFrame.contains(effectivePoint) }
    }

    /// Universal two-thumb rollover AND chorded "hold Shift + tap letter".
    private func flushPendingTouches(before incomingKey: KeyboardKey, timestamp: TimeInterval) {
        var toCommit: [(ObjectIdentifier, ActiveTouch)] = []

        for (id, active) in activeTouches {
            if active.attributes.key.action == .shift {
                if incomingKey.isCharacterInput {
                    controller.engageTemporaryShift()
                    active.consumedAsModifier = true
                }
            } else if case .normal = active.mode, isRolloverFlushable(active.attributes.key.action) {
                toCommit.append((id, active))
            }
        }

        // Commit older touches deterministically before the incoming key.
        toCommit.sort { traceRecorder.touchNumber(for: $0.0) < traceRecorder.touchNumber(for: $1.0) }

        for (id, active) in toCommit {
            traceRecorder.recordDwell(max(0, (timestamp - active.startTimestamp) * 1000.0))
            active.longPressTask?.cancel()
            activeTouches.removeValue(forKey: id)
            flushedTouchIDs.insert(id)
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
            delegate?.hideCallout()
            commitTimed(active.attributes.key, timestamp: timestamp)
            traceRecorder.record(
                kind: .rollover,
                touchID: id,
                timestamp: timestamp,
                point: active.startPoint,
                keyID: active.attributes.key.id,
                detail: "before=\(incomingKey.id.rawValue)",
                isCommit: true
            )
        }
    }

    private func isRolloverFlushable(_ action: KeyboardKey.Action) -> Bool {
        switch action {
        case .character, .symbol, .space:
            true
        case .shift, .backspace, .planeSwitch, .return, .globe:
            false
        }
    }

    private func scheduleVariantsPopup(for touchID: ObjectIdentifier) {
        guard let active = activeTouches[touchID] else { return }
        active.longPressTask?.cancel()

        active.longPressTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(340))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let current = self.activeTouches[touchID] else {
                return
            }
            guard case .normal = current.mode, !current.attributes.key.variants.isEmpty else {
                return
            }

            current.mode = .variants
            let isShifted = self.controller.shiftState.isShifted && current.attributes.key.isCharacterInput
            let variants = current.attributes.key.variants.map { option in
                isShifted && option.count == 1 ? option.uppercased() : option
            }
            self.delegate?.hideCallout()
            self.delegate?.showVariants(for: current.attributes, options: variants)
            self.feedback.modeActivated()
        }
    }

    private func scheduleSpacebarTrackpad(for touchID: ObjectIdentifier, startX: CGFloat) {
        guard let active = activeTouches[touchID] else { return }
        active.longPressTask?.cancel()

        active.longPressTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(380))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let current = self.activeTouches[touchID] else {
                return
            }
            guard case .normal = current.mode, current.attributes.key.action == .space else {
                return
            }

            current.mode = .trackpad(lastStepX: startX)
            self.controller.setTrackpadActive(true)
            self.feedback.modeActivated()
        }
    }
}
