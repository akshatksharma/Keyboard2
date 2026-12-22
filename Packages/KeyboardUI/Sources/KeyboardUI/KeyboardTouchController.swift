import KeyboardCore
import OSLog
import QuartzCore
import UIKit

@MainActor
protocol KeyboardTouchControllerDelegate: AnyObject {
    var currentAttributes: [KeyboardKeyLayoutAttributes] { get }
    var gridBounds: CGRect { get }
    var isLandscapeLayout: Bool { get }
    func markTouchDeliveredToGrid(_ touchID: ObjectIdentifier, timestamp: TimeInterval, pointInGrid: CGPoint) -> Double?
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
        var startPoint: CGPoint
        var currentPoint: CGPoint
        let startTimestamp: TimeInterval
        var lastTimestamp: TimeInterval
        var mode: Mode = .normal
        var holdWorkItem: DispatchWorkItem?

        init(attributes: KeyboardKeyLayoutAttributes, startPoint: CGPoint, startTimestamp: TimeInterval) {
            self.attributes = attributes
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

    private static let logger = Logger(
        subsystem: "com.akshatksharma.keyboard2",
        category: "touch"
    )

    private let controller: KeyboardController
    private let feedback: KeyboardFeedbackGenerator
    private let traceRecorder: TouchTraceRecorder
    private weak var delegate: (any KeyboardTouchControllerDelegate)?

    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]
    private var touchOrder: [ObjectIdentifier] = []
    private var flushedTouchIDs: Set<ObjectIdentifier> = []
    private var loggedGhostTouchIDs: Set<ObjectIdentifier> = []
    private var lastKeyTouchWallTime: TimeInterval = -.infinity

    /// Diagnostic A/B flags (configurable in Live Preview).
    var commitOnTouchDown: Bool = false
    var showsCallouts: Bool = true

    // Tuned timing & ergonomic thresholds matching Apple / Hex measurements.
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
        traceRecorder: TouchTraceRecorder,
        delegate: any KeyboardTouchControllerDelegate
    ) {
        self.controller = controller
        self.feedback = feedback
        self.traceRecorder = traceRecorder
        self.delegate = delegate
    }

    func cancelAllTouches() {
        var hadShiftHeld = false
        for (id, touch) in activeTouches {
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
            traceRecorder.releaseTouchNumber(for: id)
        }
        for id in flushedTouchIDs {
            traceRecorder.releaseTouchNumber(for: id)
        }
        activeTouches.removeAll()
        touchOrder.removeAll()
        flushedTouchIDs.removeAll()
        loggedGhostTouchIDs.removeAll()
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
        let traceEnabled = traceRecorder.isEnabled
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("TouchDown") : nil
        defer {
            if let signpost {
                KeyboardSignpost.signposter.endInterval("TouchDown", signpost)
            }
        }

        // Prevent pending UITextChecker work from firing mid-keypress.
        controller.cancelPendingSuggestions()

        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)
        let nowWall = CACurrentMediaTime()
        let allCount = traceEnabled ? (event?.allTouches?.count ?? touches.count) : 0
        let batchCount = touches.count

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            let wasTopOvershoot = point.y < 0

            let lagMs: Double
            let gateDelayMs: Double?
            if traceEnabled {
                lagMs = max(0, (nowWall - uiTouch.timestamp) * 1000.0)
                gateDelayMs = delegate?.markTouchDeliveredToGrid(id, timestamp: uiTouch.timestamp, pointInGrid: point)
                traceRecorder.recordDeliveryLag(lagMs)
                if let gateDelayMs {
                    traceRecorder.recordGateDelay(gateDelayMs)
                }
            } else {
                lagMs = 0
                gateDelayMs = nil
            }

            guard let hit = hitTest(point) else {
                if traceEnabled {
                    let boundsDesc = delegate.map { "\(Int($0.gridBounds.width))x\(Int($0.gridBounds.height))" } ?? "nil"
                    traceRecorder.record(
                        kind: .downMiss,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        detail: "bounds=\(boundsDesc) lag=\(String(format: "%.1f", lagMs))ms r=\(String(format: "%.1f", uiTouch.majorRadius))"
                    )
                    Self.logger.debug("DOWN_MISS at (\(point.x, format: .fixed(precision: 1)), \(point.y, format: .fixed(precision: 1)))")
                }
                continue
            }

            // Globe is owned by the native UIButton overlay for handleInputModeList(from:with:).
            if hit.key.action == .globe { continue }

            lastKeyTouchWallTime = nowWall

            // 1. CRITICAL PATH FIRST: cancel stale linger, depress the new keycap, and fire haptic/click
            // BEFORE any rollover commit IPC so tactile & visual response has minimal latency.
            delegate?.cancelLingers()
            delegate?.setKeyPressed(hit.key.id, pressed: true)

            if traceEnabled {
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
            } else {
                feedback.keyPressed()
            }

            // Check whether Shift is going down while Space/Backspace is still held (preserves Caps Lock).
            let preserveCapsLock = (hit.key.action == .shift) && activeTouches.values.contains { active in
                switch active.mode {
                case .normal where active.attributes.key.action == .space:
                    return true
                case .backspaceRepeating, .backspaceWordSwipe:
                    return true
                default:
                    return false
                }
            }

            // 2. Flush any earlier pending character/symbol/space touch BEFORE processing this key
            // (including Shift!) so fast two-thumb rollovers preserve exact order and casing.
            flushPendingTouches(before: hit.key, timestamp: uiTouch.timestamp)
            noteTypedDuringHeldPlaneSwitch(incomingAction: hit.key.action)

            let active = ActiveTouch(attributes: hit, startPoint: point, startTimestamp: uiTouch.timestamp)
            activeTouches[id] = active
            touchOrder.append(id)

            if traceEnabled {
                let coalescedCount = event?.coalescedTouches(for: uiTouch)?.count ?? 1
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
            }

            // 3. Process key-specific touch-down actions (using post-rollover shift state).
            switch hit.key.action {
            case .shift:
                active.mode = .shiftHolding(slideTarget: nil)
                controller.beginShiftPress(preserveCapsLock: preserveCapsLock)

            case .backspace:
                let stepWidth = standardLetterStepWidth(fallback: hit.visualFrame.width)
                active.mode = .backspaceRepeating(startX: point.x, stepWidth: stepWidth, didRepeat: false)
                let commitStart = traceEnabled ? CACurrentMediaTime() : 0
                controller.deleteBackward(byWord: false)
                if traceEnabled {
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
                }
                controller.beginBackspaceRepeat { [weak self] in
                    guard let self else { return }
                    if let current = self.activeTouches[id],
                       case let .backspaceRepeating(startX, stepWidth, _) = current.mode {
                        current.mode = .backspaceRepeating(startX: startX, stepWidth: stepWidth, didRepeat: true)
                    }
                    self.feedback.keyPressed()
                }

            case let .planeSwitch(targetPlane, _):
                // Switch immediately on touch-down; keep touch active to support hold-and-slide
                // or two-thumb chord auto-return to `returnPlane`.
                let previousPlane = controller.plane
                active.mode = .planeSwitchHolding(
                    returnPlane: previousPlane,
                    slideTarget: nil,
                    hasSlid: false,
                    typedWhileHeld: false
                )
                controller.setPlane(targetPlane)
                if traceEnabled {
                    traceRecorder.record(
                        kind: .planeSwitch,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: hit.key.id,
                        detail: "to=\(controller.plane.rawValue)"
                    )
                }

            case .space:
                if commitOnTouchDown {
                    active.mode = .alreadyCommitted
                    commitTimed(hit.key, timestamp: uiTouch.timestamp)
                } else {
                    scheduleSpacebarTrackpad(for: id)
                }

            case .character, .symbol:
                if showsCallouts, delegate?.isLandscapeLayout != true {
                    delegate?.showCallout(for: hit)
                }
                if commitOnTouchDown {
                    active.mode = .alreadyCommitted
                    commitTimed(hit.key, timestamp: uiTouch.timestamp)
                } else if !hit.key.variants.isEmpty {
                    scheduleVariantsPopup(for: id)
                }

            case .return, .globe:
                break
            }
        }

        if traceEnabled {
            inspectForGhostTouches(in: event, view: view)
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
                let nextTarget = hitTest(point).flatMap { $0.key.isCharacterInput ? $0 : nil }
                if nextTarget?.key.id != previousTarget?.key.id {
                    if let previousTarget {
                        delegate?.setKeyPressed(previousTarget.key.id, pressed: false)
                    }
                    if let nextTarget {
                        delegate?.setKeyPressed(nextTarget.key.id, pressed: true)
                        if showsCallouts, delegate?.isLandscapeLayout != true {
                            delegate?.showCallout(for: nextTarget)
                        }
                    } else {
                        delegate?.hideCallout()
                    }
                    active.mode = .shiftHolding(slideTarget: nextTarget)
                }

            case let .planeSwitchHolding(returnPlane, previousTarget, hasSlid, typedWhileHeld):
                guard !typedWhileHeld else { continue }
                let nextTarget = hitTest(point).flatMap { $0.key.isCharacterInput ? $0 : nil }
                if nextTarget?.key.id != previousTarget?.key.id {
                    if let previousTarget {
                        delegate?.setKeyPressed(previousTarget.key.id, pressed: false)
                    }
                    if let nextTarget {
                        delegate?.setKeyPressed(nextTarget.key.id, pressed: true)
                        if showsCallouts, delegate?.isLandscapeLayout != true {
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
                    // Promote to Delete Word-Swipe: stop character repeat and erase word-by-word.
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
                    // Stop repeating if finger slides vertically/far off the backspace key without swiping left.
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
                   let spaceHit = hitTest(point),
                   spaceHit.key.action == .space {
                    let dx = point.x - active.startPoint.x
                    let dy = point.y - active.startPoint.y
                    if dy >= Self.rowThreeToSpaceMinDY && dy > abs(dx) {
                        active.cancelHoldWork()
                        delegate?.hideCallout()
                        delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                        active.attributes = spaceHit
                        active.startPoint = point
                        delegate?.setKeyPressed(spaceHit.key.id, pressed: true)
                        scheduleSpacebarTrackpad(for: id)
                        continue
                    }
                }

                // Require deliberate dwell AND border-cushion travel past the key's hitFrame
                // so fast-tap thumb lift-off pre-travel never corrupts the intended character.
                let dwell = uiTouch.timestamp - active.startTimestamp
                guard dwell >= Self.slideMinDwellSeconds else { continue }
                let borderTravel = Self.distance(from: point, to: active.attributes.hitFrame)
                guard borderTravel >= Self.characterBorderCushionPoints else { continue }

                guard let newHit = hitTest(point), newHit.key.isCharacterInput else { continue }
                guard newHit.key.id != active.attributes.key.id else { continue }

                active.cancelHoldWork()

                let previousID = active.attributes.key.id
                delegate?.setKeyPressed(previousID, pressed: false)
                active.attributes = newHit
                active.startPoint = point
                delegate?.setKeyPressed(newHit.key.id, pressed: true)

                if traceRecorder.isEnabled {
                    traceRecorder.record(
                        kind: .slide,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: newHit.key.id,
                        detail: "from=\(previousID.rawValue) dist=\(String(format: "%.1f", borderTravel)) dwell=\(String(format: "%.0f", dwell * 1000))ms"
                    )
                }

                if newHit.key.supportsCallout && showsCallouts && delegate?.isLandscapeLayout != true {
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
        let traceEnabled = traceRecorder.isEnabled
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("TouchUp") : nil
        defer {
            if let signpost {
                KeyboardSignpost.signposter.endInterval("TouchUp", signpost)
            }
        }

        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)
        let nowWall = CACurrentMediaTime()
        let allCount = traceEnabled ? (event?.allTouches?.count ?? touches.count) : 0

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            loggedGhostTouchIDs.remove(id)
            touchOrder.removeAll { $0 == id }

            guard let active = activeTouches.removeValue(forKey: id) else {
                if flushedTouchIDs.remove(id) != nil {
                    if traceEnabled {
                        traceRecorder.record(
                            kind: .up,
                            touchID: id,
                            timestamp: uiTouch.timestamp,
                            point: point,
                            detail: "already_flushed"
                        )
                    }
                } else if traceEnabled {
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

            lastKeyTouchWallTime = nowWall
            if traceEnabled {
                traceRecorder.recordDwell(max(0, (uiTouch.timestamp - active.startTimestamp) * 1000.0))
            }
            active.cancelHoldWork()

            switch active.mode {
            case .alreadyCommitted:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                delegate?.hideCallout()
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "already_committed"
                    )
                }

            case let .shiftHolding(slideTarget):
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                    delegate?.hideCallout()
                    commitTimed(slideTarget.key, timestamp: uiTouch.timestamp)
                }
                controller.endShiftPress()
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: slideTarget?.key.id ?? active.attributes.key.id,
                        detail: slideTarget != nil ? "shift_slide_commit" : "shift_up",
                        isCommit: slideTarget != nil
                    )
                }

            case let .planeSwitchHolding(returnPlane, slideTarget, hasSlid, typedWhileHeld):
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                if let slideTarget {
                    delegate?.setKeyPressed(slideTarget.key.id, pressed: false)
                    delegate?.hideCallout()
                }
                if !typedWhileHeld, let slideTarget {
                    commitTimed(slideTarget.key, timestamp: uiTouch.timestamp)
                    controller.setPlane(returnPlane)
                } else if typedWhileHeld {
                    flushPendingTouches(before: active.attributes.key, timestamp: uiTouch.timestamp)
                    controller.setPlane(returnPlane)
                } else if hasSlid, active.attributes.contains(point) {
                    controller.setPlane(returnPlane)
                }
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: slideTarget?.key.id ?? active.attributes.key.id,
                        detail: slideTarget != nil ? "plane_slide_commit" : (typedWhileHeld ? "plane_chord_return" : "plane_up"),
                        isCommit: slideTarget != nil
                    )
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
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "end_backspace"
                    )
                }

            case .backspaceWordSwipe:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "end_backspace_swipe"
                    )
                }

            case .trackpad:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                controller.setTrackpadActive(false)
                if traceEnabled {
                    traceRecorder.record(
                        kind: .up,
                        touchID: id,
                        timestamp: uiTouch.timestamp,
                        point: point,
                        keyID: active.attributes.key.id,
                        detail: "end_trackpad"
                    )
                }

            case .variants:
                delegate?.setKeyPressed(active.attributes.key.id, pressed: false)
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    commitTimed(active.attributes.key, overrideText: chosen, timestamp: uiTouch.timestamp)
                    if traceEnabled {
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
                }

            case .normal:
                commitTimed(active.attributes.key, timestamp: uiTouch.timestamp)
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
                if traceEnabled {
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

        if traceEnabled {
            inspectForGhostTouches(in: event, view: view)
        }
    }

    func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?, in view: UIView) {
        let traceEnabled = traceRecorder.isEnabled
        let sortedTouches = touches.count > 1 ? touches.sorted { $0.timestamp < $1.timestamp } : Array(touches)
        let nowWall = CACurrentMediaTime()
        let allCount = traceEnabled ? (event?.allTouches?.count ?? touches.count) : 0

        for uiTouch in sortedTouches {
            let id = ObjectIdentifier(uiTouch)
            let point = uiTouch.location(in: view)
            loggedGhostTouchIDs.remove(id)
            touchOrder.removeAll { $0 == id }

            guard let active = activeTouches.removeValue(forKey: id) else {
                if flushedTouchIDs.remove(id) == nil, traceEnabled {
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

            active.cancelHoldWork()
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            if traceEnabled {
                traceRecorder.record(
                    kind: .cancel,
                    touchID: id,
                    timestamp: uiTouch.timestamp,
                    point: point,
                    keyID: active.attributes.key.id,
                    detail: "DROPPED mode=\(String(describing: active.mode))"
                )
                Self.logger.warning("CANCELLED touch on \(active.attributes.key.id.rawValue, privacy: .public) at (\(point.x, format: .fixed(precision: 1)), \(point.y, format: .fixed(precision: 1)))")
            }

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

            traceRecorder.releaseTouchNumber(for: id)
        }
    }

    // MARK: - Private Helpers

    private func commitTimed(_ key: KeyboardKey, overrideText: String? = nil, timestamp: TimeInterval) {
        guard traceRecorder.isEnabled else {
            controller.commit(key, overrideText: overrideText)
            return
        }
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
        // Clamp slight upward overshoot (from active-typing rim guard or empty bar passthrough) onto top-row keys.
        let clampedY = (point.y < 0 && point.y >= -18) ? 0 : point.y
        let effectivePoint = CGPoint(x: point.x, y: clampedY)
        return attributes.first { $0.contains(effectivePoint) }
    }

    private func standardLetterStepWidth(fallback: CGFloat) -> CGFloat {
        guard let attrs = delegate?.currentAttributes,
              let letter = attrs.first(where: { $0.row == 0 && $0.key.isCharacterInput }) else {
            return max(24, fallback * 0.75)
        }
        return max(24, letter.visualFrame.width)
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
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
    private func flushPendingTouches(before incomingKey: KeyboardKey, timestamp: TimeInterval) {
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
            if traceRecorder.isEnabled {
                traceRecorder.recordDwell(max(0, (timestamp - active.startTimestamp) * 1000.0))
            }
            active.cancelHoldWork()
            activeTouches.removeValue(forKey: id)
            touchOrder.removeAll { $0 == id }
            flushedTouchIDs.insert(id)
            delegate?.setKeyPressed(active.attributes.key.id, pressed: false)

            if case .variants = active.mode {
                let chosen = delegate?.hideVariants()
                delegate?.hideCallout()
                if let chosen {
                    commitTimed(active.attributes.key, overrideText: chosen, timestamp: timestamp)
                }
            } else {
                delegate?.hideCallout()
                commitTimed(active.attributes.key, timestamp: timestamp)
            }

            if traceRecorder.isEnabled {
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
