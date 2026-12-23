import KeyboardCore
import QuartzCore
import UIKit

@MainActor
protocol KeyboardTouchControllerDelegate: AnyObject {
    var currentAttributes: [KeyboardKeyLayoutAttributes] { get }
    var gridBounds: CGRect { get }
    var isLandscapeLayout: Bool { get }
    func setKeyPressed(_ keyID: KeyID, pressed: Bool)
    func showCallout(for attributes: KeyboardKeyLayoutAttributes)
    func hideCallout()
    func lingerCharacterRelease(keyID: KeyID, duration: TimeInterval)
    func lingerFunctionKeyRelease(keyID: KeyID, duration: TimeInterval)
    func cancelLingers()
    func showVariants(for attributes: KeyboardKeyLayoutAttributes, options: [String])
    func updateVariantSelection(at pointInGrid: CGPoint) -> Bool
    func hideVariants() -> String?
}

/// Multi-touch interaction controller supporting:
/// - Touch-down feedback/highlight before rollover IPC
/// - Instant touch-down Shift, chorded Shift+letter, and hold-Shift slide
/// - Hold-and-slide from `123` / `#+=` plus two-thumb `123` auto-return
/// - Row-3 -> Spacebar downward slide rescue and border-cushion slide retargeting
/// - Delete hold-to-repeat + slide-left word deletion with live slide-right restore
/// - 2D velocity-accelerated spacebar cursor trackpad
/// - Apple-matched callout/key linger and 120ms active-typing strip-rim guard
@MainActor
final class KeyboardTouchController {
    private enum Mode {
        case normal
        case alreadyCommitted
        case shiftHolding(slideTarget: KeyboardKeyLayoutAttributes?)
        case planeSwitchHolding(
            returnPlane: KeyboardPlane,
            slideTarget: KeyboardKeyLayoutAttributes?,
            hasSlid: Bool,
            typedWhileHeld: Bool
        )
        case backspaceRepeating(startX: CGFloat, stepWidth: CGFloat, didRepeat: Bool)
        case backspaceWordSwipe(startX: CGFloat, stepWidth: CGFloat, deletedWords: [String])
        case variants
        case trackpad(state: TrackpadCursorEngine.State)
    }

    private final class ActiveTouch {
        var attributes: KeyboardKeyLayoutAttributes
        var initialResolution: KeyHitZoneResolution
        var slideEscapeDistance: CGFloat?
        var startPoint: CGPoint
        var currentPoint: CGPoint
        let startTimestamp: TimeInterval
        var lastTimestamp: TimeInterval
        var mode: Mode = .normal
        var holdWorkItem: DispatchWorkItem?

        init(
            resolution: KeyHitZoneResolution,
            startPoint: CGPoint,
            startTimestamp: TimeInterval
        ) {
            self.attributes = resolution.attributes
            self.initialResolution = resolution
            self.slideEscapeDistance = resolution.slideEscapeDistance
            self.startPoint = startPoint
            self.currentPoint = startPoint
            self.startTimestamp = startTimestamp
            self.lastTimestamp = startTimestamp
        }

        func cancelHoldWork() {
            holdWorkItem?.cancel()
            holdWorkItem = nil
        }
    }

    private let controller: KeyboardController
    private let feedback: KeyboardFeedbackGenerator
    private weak var delegate: (any KeyboardTouchControllerDelegate)?

    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]
    private var touchOrder: [ObjectIdentifier] = []
    private var flushedTouchIDs: Set<ObjectIdentifier> = []
    private var lastKeyTouchWallTime: TimeInterval = -.infinity

    private static let activeTypingStripGuardSeconds: TimeInterval = 0.12
    private static let characterBorderCushionPoints: CGFloat = 12.5
    private static let slideMinDwellSeconds: TimeInterval = 0.14
    private static let variantsHoldDelay: TimeInterval = 0.36
    private static let trackpadHoldDelay: TimeInterval = 0.35
    private static let characterLingerDuration: TimeInterval = 0.045
    private static let functionLingerDuration: TimeInterval = 0.060
    private static let rowThreeToSpaceMinDY: CGFloat = 10.0

    /// True while any key is held down or within 120 ms of the last key touch
    /// (used by `KeyboardInputView` to route bottom-8pt strip rim touches straight to Row 1).
    var isActivelyTyping: Bool {
        if !activeTouches.isEmpty { return true }
        let elapsed = CACurrentMediaTime() - lastKeyTouchWallTime
        return elapsed >= 0 && elapsed < Self.activeTypingStripGuardSeconds
    }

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
        var hadShiftHeld = false
        for (_, touch) in activeTouches {
            touch.cancelHoldWork()
            delegate?.setKeyPressed(touch.attributes.key.id, pressed: false)
            switch touch.mode {
            case let .shiftHolding(slideTarget):
                hadShiftHeld = true
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                }
            case let .planeSwitchHolding(_, slideTarget, _, _):
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                }
            default:
                break
            }
        }
        activeTouches.removeAll()
        touchOrder.removeAll()
        flushedTouchIDs.removeAll()
        controller.endBackspaceRepeat()
        controller.setTrackpadActive(false)
        if hadShiftHeld {
            controller.endShiftPress()
        }
        delegate?.cancelLingers()
        delegate?.hideCallout()
        _ = delegate?.hideVariants()
    }

    func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        // Prevent pending UITextChecker work from firing mid-keypress.
        controller.cancelPendingSuggestions()

        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)
        let nowWall = CACurrentMediaTime()

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)

            guard let rawHit = staticHitTest(point) else { continue }

            // Globe is owned by the native UIButton overlay for handleInputModeList(from:with:).
            if rawHit.key.action == .globe { continue }

            lastKeyTouchWallTime = nowWall

            // 1. Fire tactile/audio click immediately BEFORE any rollover IPC so haptic latency stays minimal.
            feedback.keyPressed()

            // Check whether Shift is going down while Space/Backspace is still held (preserves Caps Lock).
            let preserveCapsLock = (rawHit.key.action == .shift) && activeTouches.values.contains { active in
                switch active.mode {
                case .normal where active.attributes.key.action == .space:
                    return true
                case .backspaceRepeating, .backspaceWordSwipe:
                    return true
                default:
                    return false
                }
            }

            // 2. Flush any earlier pending character/symbol/space touch BEFORE dynamic hit resolution
            // so fast two-thumb rollovers update `typingContext` (e.g. "sq" -> "u" claims "i" border)
            // and preserve exact character order and casing.
            flushPendingTouches()
            noteTypedDuringHeldPlaneSwitch(incomingAction: rawHit.key.action)

            // 3. Resolve dynamic tap zones against the post-rollover context.
            let resolution: KeyHitZoneResolution
            if rawHit.key.isCharacterInput, let resolved = resolveHit(at: point) {
                resolution = resolved
            } else {
                resolution = KeyHitZoneResolution(unadjusted: rawHit)
            }
            let hit = resolution.attributes

            // 4. Cancel stale linger and depress the resolved keycap.
            delegate?.cancelLingers()
            delegate?.setKeyPressed(hit.key.id, pressed: true)

            let active = ActiveTouch(
                resolution: resolution,
                startPoint: point,
                startTimestamp: uiTouch.timestamp
            )
            activeTouches[id] = active
            touchOrder.append(id)

            // 5. Process key-specific touch-down actions (using post-rollover shift state).
            switch hit.key.action {
            case .shift:
                active.mode = .shiftHolding(slideTarget: nil)
                controller.beginShiftPress(preserveCapsLock: preserveCapsLock)

            case .backspace:
                let stepWidth = standardLetterStepWidth(fallback: hit.visualFrame.width)
                active.mode = .backspaceRepeating(startX: point.x, stepWidth: stepWidth, didRepeat: false)
                controller.deleteBackward(byWord: false)
                controller.beginBackspaceRepeat { [weak self] in
                    guard let self else { return }
                    if let current = self.activeTouches[id],
                       case let .backspaceRepeating(startX, stepWidth, _) = current.mode {
                        current.mode = .backspaceRepeating(startX: startX, stepWidth: stepWidth, didRepeat: true)
                    }
                    self.feedback.keyPressed()
                }

            case let .planeSwitch(targetPlane, _):
                let previousPlane = controller.plane
                active.mode = .planeSwitchHolding(
                    returnPlane: previousPlane,
                    slideTarget: nil,
                    hasSlid: false,
                    typedWhileHeld: false
                )
                controller.setPlane(targetPlane)

            case .space:
                scheduleSpacebarTrackpad(for: id)

            case .character, .symbol:
                if delegate?.isLandscapeLayout != true {
                    delegate?.showCallout(for: hit)
                }
                if !hit.key.variants.isEmpty {
                    scheduleVariantsPopup(for: id)
                }

            case .return, .globe:
                break
            }
        }
    }

    func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            guard let active = activeTouches[id] else { continue }
            let point = uiTouch.location(in: view)
            active.currentPoint = point
            active.lastTimestamp = uiTouch.timestamp

            switch active.mode {
            case .alreadyCommitted:
                break

            case var .trackpad(state):
                let delta = state.move(to: point, time: uiTouch.timestamp)
                active.mode = .trackpad(state: state)
                if delta != 0 {
                    controller.adjustCursor(by: delta)
                }

            case .variants:
                if delegate?.updateVariantSelection(at: point) == true {
                    feedback.selectionChanged()
                }

            case let .shiftHolding(previousTarget):
                let nextTarget = staticHitTest(point).flatMap { $0.key.isCharacterInput ? $0 : nil }
                if nextTarget?.key.id != previousTarget?.key.id {
                    if let previousTarget {
                        delegate?.setKeyPressed(previousTarget.key.id, pressed: false)
                    }
                    if let nextTarget {
                        delegate?.setKeyPressed(nextTarget.key.id, pressed: true)
                        if delegate?.isLandscapeLayout != true {
                            delegate?.showCallout(for: nextTarget)
                        }
                    } else {
                        delegate?.hideCallout()
                    }
                    active.mode = .shiftHolding(slideTarget: nextTarget)
                }

            case let .planeSwitchHolding(returnPlane, previousTarget, hasSlid, typedWhileHeld):
                guard !typedWhileHeld else { continue }
                let nextTarget = staticHitTest(point).flatMap { $0.key.isCharacterInput ? $0 : nil }
                if nextTarget?.key.id != previousTarget?.key.id {
                    if let previousTarget {
                        delegate?.setKeyPressed(previousTarget.key.id, pressed: false)
                    }
                    if let nextTarget {
                        delegate?.setKeyPressed(nextTarget.key.id, pressed: true)
                        if delegate?.isLandscapeLayout != true {
                            delegate?.showCallout(for: nextTarget)
                        }
                    } else {
                        delegate?.hideCallout()
                    }
                    active.mode = .planeSwitchHolding(
                        returnPlane: returnPlane,
                        slideTarget: nextTarget,
                        hasSlid: hasSlid || (nextTarget != nil),
                        typedWhileHeld: false
                    )
                }

            case let .backspaceRepeating(startX, stepWidth, _):
                let slideLeft = startX - point.x
                if slideLeft >= stepWidth {
                    controller.endBackspaceRepeat()
                    var deletedWords: [String] = []
                    let wanted = max(1, Int(floor(slideLeft / stepWidth)))
                    while deletedWords.count < wanted, let word = controller.deleteSwipeWord() {
                        deletedWords.append(word)
                        feedback.selectionChanged()
                    }
                    active.mode = .backspaceWordSwipe(
                        startX: startX,
                        stepWidth: stepWidth,
                        deletedWords: deletedWords
                    )
                } else if !active.attributes.hitFrame.insetBy(dx: -16, dy: -20).contains(point) {
                    controller.endBackspaceRepeat()
                    delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                    active.mode = .alreadyCommitted
                }

            case var .backspaceWordSwipe(startX, stepWidth, deletedWords):
                let wanted = max(0, Int(floor((startX - point.x) / stepWidth)))
                while deletedWords.count < wanted, let word = controller.deleteSwipeWord() {
                    deletedWords.append(word)
                    feedback.selectionChanged()
                }
                while deletedWords.count > wanted, let restored = deletedWords.popLast() {
                    controller.restoreDeletedText(restored)
                    feedback.selectionChanged()
                }
                active.mode = .backspaceWordSwipe(
                    startX: startX,
                    stepWidth: stepWidth,
                    deletedWords: deletedWords
                )

            case .normal:
                // Lock spacebar and return keys against accidental slide-off during fast typing.
                switch active.attributes.key.action {
                case .shift, .space, .return, .planeSwitch, .globe, .backspace:
                    continue
                case .character, .symbol:
                    break
                }

                // Ergonomic rescue: thumb landed on lower half of Row 3 (z..m) and slid predominantly
                // downward onto Spacebar -> retarget cleanly to Spacebar.
                if active.attributes.row == 2,
                   active.startPoint.y >= active.attributes.visualFrame.midY,
                   let spaceHit = staticHitTest(point),
                   spaceHit.key.action == .space {
                    let dx = point.x - active.startPoint.x
                    let dy = point.y - active.startPoint.y
                    if dy >= Self.rowThreeToSpaceMinDY && dy > abs(dx) {
                        active.cancelHoldWork()
                        delegate?.hideCallout()
                        delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                        controller.noteKeySlideRetargeted(from: active.initialResolution, to: spaceHit, at: point)
                        active.attributes = spaceHit
                        active.initialResolution = KeyHitZoneResolution(unadjusted: spaceHit)
                        active.slideEscapeDistance = nil
                        active.startPoint = point
                        delegate?.setKeyPressed(spaceHit.key.id, pressed: true)
                        scheduleSpacebarTrackpad(for: id)
                        continue
                    }
                }

                // Require deliberate dwell AND border-cushion travel past the key's hitFrame
                // so fast-tap thumb lift-off pre-travel never corrupts the intended character.
                // Dynamically claimed touches use the resolver's tighter `slideEscapeDistance`
                // so a user who sees an unexpected callout can nudge cleanly back onto the physical key.
                let dwell = uiTouch.timestamp - active.startTimestamp
                guard dwell >= Self.slideMinDwellSeconds else { continue }
                let borderTravel = Self.distance(from: point, to: active.attributes.hitFrame)
                let borderCushion = active.slideEscapeDistance ?? Self.characterBorderCushionPoints
                guard borderTravel >= borderCushion else { continue }

                guard let newHit = staticHitTest(point), newHit.key.isCharacterInput else { continue }
                guard newHit.key.id != active.attributes.key.id else { continue }

                active.cancelHoldWork()

                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                controller.noteKeySlideRetargeted(from: active.initialResolution, to: newHit, at: point)
                active.attributes = newHit
                active.initialResolution = KeyHitZoneResolution(unadjusted: newHit)
                active.slideEscapeDistance = nil
                active.startPoint = point
                delegate?.setKeyPressed(newHit.key.id, pressed: true)

                if newHit.key.supportsCallout && delegate?.isLandscapeLayout != true {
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
        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)
        let nowWall = CACurrentMediaTime()

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            touchOrder.removeAll { $0 == id }

            guard let active = activeTouches.removeValue(forKey: id) else {
                flushedTouchIDs.remove(id)
                continue
            }

            lastKeyTouchWallTime = nowWall
            active.cancelHoldWork()

            switch active.mode {
            case .alreadyCommitted:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                delegate?.hideCallout()

            case let .shiftHolding(slideTarget):
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                    delegate?.hideCallout()
                    controller.commit(slideTarget.key)
                    controller.noteKeyCommitted(KeyHitZoneResolution(unadjusted: slideTarget), at: point)
                }
                controller.endShiftPress()

            case let .planeSwitchHolding(returnPlane, slideTarget, hasSlid, typedWhileHeld):
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                    delegate?.hideCallout()
                }
                if !typedWhileHeld, let slideTarget {
                    controller.commit(slideTarget.key)
                    controller.noteKeyCommitted(KeyHitZoneResolution(unadjusted: slideTarget), at: point)
                    controller.setPlane(returnPlane)
                } else if typedWhileHeld {
                    flushPendingTouches()
                    controller.setPlane(returnPlane)
                } else if hasSlid, active.attributes.contains(point) {
                    controller.setPlane(returnPlane)
                }

            case let .backspaceRepeating(_, _, didRepeat):
                controller.endBackspaceRepeat()
                if didRepeat {
                    delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                } else {
                    delegate?.lingerFunctionKeyRelease(
                        keyID: active.attributes.key.id,
                        duration: Self.functionLingerDuration
                    )
                }

            case .backspaceWordSwipe:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            case .trackpad:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                controller.setTrackpadActive(false)

            case .variants:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    controller.commit(active.attributes.key, overrideText: chosen)
                    controller.noteKeyCommitted(KeyHitZoneResolution(unadjusted: active.attributes), at: active.startPoint)
                }

            case .normal:
                controller.commit(active.attributes.key)
                controller.noteKeyCommitted(active.initialResolution, at: active.startPoint)
                if active.attributes.key.isCharacterInput {
                    if activeTouches.isEmpty {
                        delegate?.lingerCharacterRelease(
                            keyID: active.attributes.key.id,
                            duration: Self.characterLingerDuration
                        )
                    } else {
                        delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                        delegate?.hideCallout()
                    }
                } else {
                    delegate?.hideCallout()
                    delegate?.lingerFunctionKeyRelease(
                        keyID: active.attributes.key.id,
                        duration: Self.functionLingerDuration
                    )
                }
            }
        }
    }

    func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            touchOrder.removeAll { $0 == id }

            guard let active = activeTouches.removeValue(forKey: id) else {
                flushedTouchIDs.remove(id)
                continue
            }

            active.cancelHoldWork()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            switch active.mode {
            case let .shiftHolding(slideTarget):
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                }
                delegate?.hideCallout()
                controller.endShiftPress()
            case let .planeSwitchHolding(_, slideTarget, _, _):
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                }
                delegate?.hideCallout()
            case .backspaceRepeating:
                controller.endBackspaceRepeat()
            case .backspaceWordSwipe:
                break
            case .trackpad:
                controller.setTrackpadActive(false)
            case .variants:
                _ = delegate?.hideVariants()
                delegate?.hideCallout()
            case .normal, .alreadyCommitted:
                delegate?.hideCallout()
            }
        }
    }

    // MARK: - Private Helpers

    private func clampedGridPoint(_ point: CGPoint) -> CGPoint {
        // Clamp slight upward overshoot (from active-typing rim guard or empty bar passthrough) onto top-row keys.
        let clampedY = (point.y < 0 && point.y >= -18) ? 0 : point.y
        return CGPoint(x: point.x, y: clampedY)
    }

    private func staticHitTest(_ point: CGPoint) -> KeyboardKeyLayoutAttributes? {
        guard let attributes = delegate?.currentAttributes, !attributes.isEmpty else { return nil }
        return KeyHitZoneGeometry.staticHit(at: clampedGridPoint(point), in: attributes)
    }

    private func resolveHit(at point: CGPoint) -> KeyHitZoneResolution? {
        guard let delegate, !delegate.currentAttributes.isEmpty else { return nil }
        return controller.resolveKeyHit(
            at: clampedGridPoint(point),
            in: delegate.currentAttributes,
            gridSize: delegate.gridBounds.size,
            isLandscape: delegate.isLandscapeLayout
        )
    }

    private func standardLetterStepWidth(fallback: CGFloat) -> CGFloat {
        guard let attrs = delegate?.currentAttributes,
              let letter = attrs.first(where: { $0.row == 0 && $0.key.isCharacterInput }) else {
            return max(24, fallback * 0.75)
        }
        return max(24, letter.visualFrame.width)
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        KeyHitZoneGeometry.distance(from: point, to: rect)
    }

    private func noteTypedDuringHeldPlaneSwitch(incomingAction: KeyboardKey.Action) {
        switch incomingAction {
        case .character, .symbol, .space, .backspace, .return:
            break
        case .shift, .planeSwitch, .globe:
            return
        }
        for (_, active) in activeTouches {
            if case let .planeSwitchHolding(returnPlane, slideTarget, hasSlid, false) = active.mode {
                active.mode = .planeSwitchHolding(
                    returnPlane: returnPlane,
                    slideTarget: slideTarget,
                    hasSlid: hasSlid,
                    typedWhileHeld: true
                )
            }
        }
    }

    /// Universal two-thumb rollover committing held character/symbol/space/variant touches
    /// in strict touch-down order before processing an incoming key.
    private func flushPendingTouches() {
        var toCommit: [(ObjectIdentifier, ActiveTouch)] = []

        for id in touchOrder {
            guard let active = activeTouches[id] else { continue }
            if case .normal = active.mode, isRolloverFlushable(active.attributes.key.action) {
                toCommit.append((id, active))
            } else if case .variants = active.mode {
                toCommit.append((id, active))
            }
        }

        for (id, active) in toCommit {
            active.cancelHoldWork()
            activeTouches.removeValue(forKey: id)
            touchOrder.removeAll { $0 == id }
            flushedTouchIDs.insert(id)
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            if case .variants = active.mode {
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    controller.commit(active.attributes.key, overrideText: chosen)
                    controller.noteKeyCommitted(KeyHitZoneResolution(unadjusted: active.attributes), at: active.startPoint)
                }
            } else {
                delegate?.hideCallout()
                controller.commit(active.attributes.key)
                controller.noteKeyCommitted(active.initialResolution, at: active.startPoint)
            }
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
        active.cancelHoldWork()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let current = self.activeTouches[touchID] else { return }
                current.holdWorkItem = nil
                guard case .normal = current.mode, !current.attributes.key.variants.isEmpty else {
                    return
                }
                let drift = hypot(
                    current.currentPoint.x - current.startPoint.x,
                    current.currentPoint.y - current.startPoint.y
                )
                guard drift <= 12.0 else { return }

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
        active.holdWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.variantsHoldDelay, execute: work)
    }

    private func scheduleSpacebarTrackpad(for touchID: ObjectIdentifier) {
        guard let active = activeTouches[touchID] else { return }
        active.cancelHoldWork()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let current = self.activeTouches[touchID] else { return }
                current.holdWorkItem = nil
                guard case .normal = current.mode, current.attributes.key.action == .space else {
                    return
                }
                let drift = hypot(
                    current.currentPoint.x - current.startPoint.x,
                    current.currentPoint.y - current.startPoint.y
                )
                guard drift <= 14.0 else { return }

                let (before, after) = self.controller.trackpadContext()
                let wrapWidth = max(120, (self.delegate?.gridBounds.width ?? 393) - 40)
                let state = TrackpadCursorEngine.State(
                    before: before,
                    after: after,
                    wrapWidth: wrapWidth,
                    startPoint: current.currentPoint,
                    startTime: current.lastTimestamp
                )
                current.mode = .trackpad(state: state)
                self.controller.setTrackpadActive(true)
                self.feedback.modeActivated()
            }
        }
        active.holdWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.trackpadHoldDelay, execute: work)
    }
}
