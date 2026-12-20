import KeyboardCore
import OSLog
import UIKit

@MainActor
protocol KeyboardTouchControllerDelegate: AnyObject {
    var currentAttributes: [KeyboardKeyLayoutAttributes] { get }
    var gridBounds: CGRect { get }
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
        var mode: Mode = .normal
        var consumedAsModifier: Bool = false
        var longPressTask: Task<Void, Never>?

        init(attributes: KeyboardKeyLayoutAttributes, startPoint: CGPoint) {
            self.attributes = attributes
            self.startPoint = startPoint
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

    private let trackpadStepPoints: CGFloat = 9.0
    /// Minimum thumb travel (in points) before retargeting a character key during a fast tap.
    private let slideHysteresisPoints: CGFloat = 10.0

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
        activeTouches.removeAll()
        controller.endBackspaceRepeat()
        controller.setTrackpadActive(false)
        delegate?.hideCallout()
        _ = delegate?.hideVariants()
    }

    func touchesBegan(_ touches: Set<UITouch>, in view: UIView) {
        // Sort by hardware timestamp so two thumbs landing in the same 120Hz frame preserve order.
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            let wasTopOvershoot = point.y < 0

            guard let hit = hitTest(point) else {
                let boundsDesc = delegate.map { "\(Int($0.gridBounds.width))x\(Int($0.gridBounds.height))" } ?? "nil"
                traceRecorder.record(
                    kind: .downMiss,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    detail: "bounds=\(boundsDesc)"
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

            let active = ActiveTouch(attributes: hit, startPoint: point)
            activeTouches[id] = active

            let detail = wasTopOvershoot
                ? "active=\(activeTouches.count) top_overshoot"
                : "active=\(activeTouches.count)"
            traceRecorder.record(
                kind: .down,
                touchID: id,
                timestamp: uiTouch.timestamp,
                point: point,
                keyID: hit.key.id,
                detail: detail
            )

            delegate?.setKeyPressed(hit.key.id, pressed: true)
            feedback.keyPressed()

            switch hit.key.action {
            case .backspace:
                // Delete immediately on touch-down for snappy feel, then accelerate while held.
                active.mode = .backspaceRepeating
                controller.deleteBackward(byWord: false)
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
                controller.commit(hit.key)
                traceRecorder.record(
                    kind: .planeSwitch,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: hit.key.id,
                    detail: "to=\(controller.plane.rawValue)"
                )

            case .space:
                scheduleSpacebarTrackpad(for: id, startX: point.x)

            case .character, .symbol:
                delegate?.showCallout(for: hit)
                if !hit.key.variants.isEmpty {
                    scheduleVariantsPopup(for: id)
                }

            case .shift, .return, .globe:
                break
            }
        }
    }

    func touchesMoved(_ touches: Set<UITouch>, in view: UIView) {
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

                // Require deliberate finger travel before retargeting so natural fast-tap thumb roll doesn't misfire.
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
                    detail: "from=\(previousID.rawValue) dist=\(String(format: "%.1f", travel))"
                )

                if newHit.key.supportsCallout {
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

    func touchesEnded(_ touches: Set<UITouch>, in view: UIView) {
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)

            guard let active = activeTouches.removeValue(forKey: id) else {
                traceRecorder.record(
                    kind: .up,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    detail: "already_flushed"
                )
                traceRecorder.releaseTouchNumber(for: id)
                continue
            }

            active.longPressTask?.cancel()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            switch active.mode {
            case .alreadyCommitted:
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
                    controller.commit(active.attributes.key, overrideText: chosen)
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
                    controller.commit(active.attributes.key)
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
    }

    func touchesCancelled(_ touches: Set<UITouch>, in view: UIView) {
        let sortedTouches = touches.sorted { $0.timestamp < $1.timestamp }

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)

            guard let active = activeTouches.removeValue(forKey: id) else {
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
            active.longPressTask?.cancel()
            activeTouches.removeValue(forKey: id)
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
            delegate?.hideCallout()
            controller.commit(active.attributes.key)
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
