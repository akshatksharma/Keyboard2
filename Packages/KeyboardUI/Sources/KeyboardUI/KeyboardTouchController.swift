import KeyboardCore
import UIKit

@MainActor
protocol KeyboardTouchControllerDelegate: AnyObject {
    var currentAttributes: [KeyboardKeyLayoutAttributes] { get }
    func setKeyPressed(_ keyID: KeyID, pressed: Bool)
    func showCallout(for attributes: KeyboardKeyLayoutAttributes)
    func hideCallout()
    func showVariants(for attributes: KeyboardKeyLayoutAttributes, options: [String])
    func updateVariantSelection(at pointInGrid: CGPoint) -> Bool
    func hideVariants() -> String?
}

/// Multi-touch interaction controller supporting rollover typing, hold-Shift+letter,
/// backspace repeat, spacebar trackpad scrubbing, and long-press variants.
@MainActor
final class KeyboardTouchController {
    private enum Mode {
        case normal
        case backspaceRepeating
        case variants
        case trackpad(lastStepX: CGFloat)
    }

    private final class ActiveTouch {
        var attributes: KeyboardKeyLayoutAttributes
        var mode: Mode = .normal
        var consumedAsModifier: Bool = false
        var longPressTask: Task<Void, Never>?

        init(attributes: KeyboardKeyLayoutAttributes) {
            self.attributes = attributes
        }
    }

    private let controller: KeyboardController
    private let feedback: KeyboardFeedbackGenerator
    private weak var delegate: (any KeyboardTouchControllerDelegate)?
    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]

    private let trackpadStepPoints: CGFloat = 9.0

    init(
        controller: KeyboardController,
        feedback: KeyboardFeedbackGenerator,
        delegate: any KeyboardTouchControllerDelegate
    ) {
        self.controller = controller
        self.feedback = feedback
        self.delegate = delegate
    }

    func cancelAllTouches() {
        for (_, touch) in activeTouches {
            touch.longPressTask?.cancel()
            delegate?.setKeyPressed(touch.attributes.key.id, pressed: false)
        }
        activeTouches.removeAll()
        controller.endBackspaceRepeat()
        controller.setTrackpadActive(false)
        delegate?.hideCallout()
        _ = delegate?.hideVariants()
    }

    func touchesBegan(_ touches: Set<UITouch>, in view: UIView) {
        feedback.prepare()

        for uiTouch in touches {
            let point = uiTouch.location(in: view)
            guard let hit = hitTest(point) else { continue }

            // Globe is owned by the native UIButton overlay for handleInputModeList(from:with:).
            if hit.key.action == .globe { continue }

            // Handle multi-touch interactions with already-active fingers.
            if hit.key.isCharacterInput {
                handleMultiTouchBeforeCharacterDown()
            }

            let id = ObjectIdentifier(uiTouch)
            let active = ActiveTouch(attributes: hit)
            activeTouches[id] = active

            delegate?.setKeyPressed(hit.key.id, pressed: true)
            feedback.keyPressed()

            switch hit.key.action {
            case .backspace:
                // Delete immediately on touch-down for snappy feel, then accelerate while held.
                active.mode = .backspaceRepeating
                controller.deleteBackward(byWord: false)
                controller.beginBackspaceRepeat { [weak self] in
                    self?.feedback.keyPressed()
                }

            case .space:
                scheduleSpacebarTrackpad(for: id, startX: point.x)

            case .character, .symbol:
                delegate?.showCallout(for: hit)
                if !hit.key.variants.isEmpty {
                    scheduleVariantsPopup(for: id)
                }

            case .shift, .planeSwitch, .return, .globe:
                break
            }
        }
    }

    func touchesMoved(_ touches: Set<UITouch>, in view: UIView) {
        for uiTouch in touches {
            let id = ObjectIdentifier(uiTouch)
            guard let active = activeTouches[id] else { continue }
            let point = uiTouch.location(in: view)

            switch active.mode {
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
                    activeTouches.removeValue(forKey: id)
                }

            case .normal:
                guard let newHit = hitTest(point), newHit.key.action != .globe else { continue }
                guard newHit.key.id != active.attributes.key.id else { continue }

                // Don't slide off a held Shift modifier or off Spacebar into a letter accidentally.
                if active.attributes.key.action == .shift { continue }

                active.longPressTask?.cancel()
                active.longPressTask = nil

                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                active.attributes = newHit
                delegate?.setKeyPressed(newHit.key.id, pressed: true)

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
        for uiTouch in touches {
            let id = ObjectIdentifier(uiTouch)
            guard let active = activeTouches.removeValue(forKey: id) else { continue }

            active.longPressTask?.cancel()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            switch active.mode {
            case .backspaceRepeating:
                controller.endBackspaceRepeat()

            case .trackpad:
                controller.setTrackpadActive(false)

            case .variants:
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    controller.commit(active.attributes.key, overrideText: chosen)
                }

            case .normal:
                delegate?.hideCallout()
                if active.attributes.key.action == .shift && active.consumedAsModifier {
                    // Shift was already used as a chorded modifier; release cleanly.
                    continue
                }
                controller.commit(active.attributes.key)
            }
        }
    }

    func touchesCancelled(_ touches: Set<UITouch>, in view: UIView) {
        for uiTouch in touches {
            let id = ObjectIdentifier(uiTouch)
            guard let active = activeTouches.removeValue(forKey: id) else { continue }

            active.longPressTask?.cancel()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            switch active.mode {
            case .backspaceRepeating:
                controller.endBackspaceRepeat()
            case .trackpad:
                controller.setTrackpadActive(false)
            case .variants:
                _ = delegate?.hideVariants()
                delegate?.hideCallout()
            case .normal:
                delegate?.hideCallout()
            }
        }
    }

    // MARK: - Private Helpers

    private func hitTest(_ point: CGPoint) -> KeyboardKeyLayoutAttributes? {
        guard let attributes = delegate?.currentAttributes else { return nil }
        return attributes.first { $0.hitFrame.contains(point) }
    }

    /// Implements two-thumb rollover AND chorded "hold Shift + tap letter".
    private func handleMultiTouchBeforeCharacterDown() {
        var toCommit: [(ObjectIdentifier, ActiveTouch)] = []

        for (id, active) in activeTouches {
            if active.attributes.key.action == .shift {
                controller.engageTemporaryShift()
                active.consumedAsModifier = true
            } else if case .normal = active.mode, active.attributes.key.isCharacterInput {
                toCommit.append((id, active))
            }
        }

        for (id, active) in toCommit {
            active.longPressTask?.cancel()
            activeTouches.removeValue(forKey: id)
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
            delegate?.hideCallout()
            controller.commit(active.attributes.key)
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
