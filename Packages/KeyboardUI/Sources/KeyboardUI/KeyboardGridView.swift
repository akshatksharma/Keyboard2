import KeyboardCore
import QuartzCore
import UIKit

@MainActor
protocol KeyboardGridOverlayDelegate: AnyObject {
    func gridView(_ gridView: KeyboardGridView, didUpdateGlobeHitFrame frame: CGRect?)
    func gridView(_ gridView: KeyboardGridView, showCalloutText text: String, anchorFrameInGrid: CGRect)
    func gridViewHideCallout(_ gridView: KeyboardGridView)
    func gridView(_ gridView: KeyboardGridView, showVariants options: [String], anchorFrameInGrid: CGRect)
    func gridView(_ gridView: KeyboardGridView, updateVariantSelectionAt pointInGrid: CGPoint) -> Bool
    func gridViewHideVariants(_ gridView: KeyboardGridView) -> String?
}

/// Hosts pooled KeyboardKeyViews and owns multi-touch event routing for the key grid.
final class KeyboardGridView: UIView {
    private let controller: KeyboardController
    private let feedback: KeyboardFeedbackGenerator
    private let traceRecorder: TouchTraceRecorder
    private var touchController: KeyboardTouchController!
    private let touchRecognizer = KeyboardTouchGestureRecognizer()
    weak var overlayDelegate: (any KeyboardGridOverlayDelegate)?
    weak var touchProbe: TouchProbeGestureRecognizer?
    var onGridTouchDelivered: ((TimeInterval, CGPoint) -> Void)?

    var commitOnTouchDown: Bool {
        get { touchController.commitOnTouchDown }
        set { touchController.commitOnTouchDown = newValue }
    }

    var showsCallouts: Bool {
        get { touchController.showsCallouts }
        set { touchController.showsCallouts = newValue }
    }

    var isActivelyTyping: Bool {
        touchController.isActivelyTyping
    }

    var metrics: KeyboardLayoutMetrics = .portraitPhone {
        didSet {
            if metrics != oldValue {
                lastLaidOutBounds = .zero
                setNeedsLayout()
            }
        }
    }

    private var keyViewPool: [KeyboardKeyView] = []
    private var activeViewsByKeyID: [KeyID: KeyboardKeyView] = [:]
    private(set) var currentAttributes: [KeyboardKeyLayoutAttributes] = []

    private var lastLayout: [[KeyboardKey]] = []
    private var lastLaidOutBounds: CGRect = .zero

    // Apple-matched visual linger timers (45 ms character callout/keycap, 60 ms function keys).
    private var lingeringCharacterKeyID: KeyID?
    private var characterLingerWork: DispatchWorkItem?
    private var functionLingerWork: [KeyID: DispatchWorkItem] = [:]

    init(
        controller: KeyboardController,
        feedback: KeyboardFeedbackGenerator,
        traceRecorder: TouchTraceRecorder
    ) {
        self.controller = controller
        self.feedback = feedback
        self.traceRecorder = traceRecorder
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        touchController = KeyboardTouchController(
            controller: controller,
            feedback: feedback,
            traceRecorder: traceRecorder,
            delegate: self
        )

        touchRecognizer.onTouchesBegan = { [weak self] touches, event in
            guard let self else { return }
            self.touchController.touchesBegan(touches, with: event, in: self)
        }
        touchRecognizer.onTouchesMoved = { [weak self] touches, event in
            guard let self else { return }
            self.touchController.touchesMoved(touches, with: event, in: self)
        }
        touchRecognizer.onTouchesEnded = { [weak self] touches, event in
            guard let self else { return }
            self.touchController.touchesEnded(touches, with: event, in: self)
        }
        touchRecognizer.onTouchesCancelled = { [weak self] touches, event in
            guard let self else { return }
            self.touchController.touchesCancelled(touches, with: event, in: self)
        }
        addGestureRecognizer(touchRecognizer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - iOS 26 Observation-Tracked Updates

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        // Structural state ONLY: plane, keyboardType, needsGlobeKey, and bounds.
        let layout = KeyboardLayoutProvider.layout(
            for: controller.plane,
            keyboardType: controller.keyboardType,
            needsGlobeKey: controller.needsGlobeKey
        )

        guard layout != lastLayout || bounds.size != lastLaidOutBounds.size else {
            return
        }

        let traceEnabled = traceRecorder.isEnabled
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("GridLayout") : nil
        let start = traceEnabled ? CACurrentMediaTime() : 0

        lastLayout = layout
        lastLaidOutBounds = bounds

        let attributes = KeyboardLayoutCalculator.attributes(
            for: layout,
            in: bounds.size,
            metrics: metrics
        )
        currentAttributes = attributes

        rebindPool(with: attributes)

        let globeFrame = attributes.first(where: { $0.key.action == .globe })?.hitFrame
        overlayDelegate?.gridView(self, didUpdateGlobeHitFrame: globeFrame)

        // Ensure newly bound keys immediately receive current visual styling.
        applyCurrentRenderContext()

        if let signpost {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            KeyboardSignpost.signposter.endInterval("GridLayout", signpost)
            traceRecorder.recordLatency(category: .gridLayout, durationMs: durationMs, timestamp: start)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        // Visual state ONLY: shiftState, returnKeyType, theme, colorScheme, isTrackpadActive.
        // Changing these updates labels/colors with ZERO layout pass on KeyboardGridView.
        let traceEnabled = traceRecorder.isEnabled
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("GridUpdateProperties") : nil
        let start = traceEnabled ? CACurrentMediaTime() : 0
        applyCurrentRenderContext()
        if let signpost {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            KeyboardSignpost.signposter.endInterval("GridUpdateProperties", signpost)
            traceRecorder.recordLatency(category: .gridProps, durationMs: durationMs, timestamp: start)
        }
    }

    func cancelActiveTouches() {
        cancelLingers()
        touchRecognizer.cancelTracking()
        touchController.cancelAllTouches()
    }

    func purgeCaches() {
        KeyboardKeyView.purgeSymbolCache()
    }

    // MARK: - Pool Management

    private func rebindPool(with attributes: [KeyboardKeyLayoutAttributes]) {
        while keyViewPool.count < attributes.count {
            let keyView = KeyboardKeyView(frame: .zero)
            addSubview(keyView)
            keyViewPool.append(keyView)
        }

        activeViewsByKeyID.removeAll(keepingCapacity: true)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for (index, keyView) in keyViewPool.enumerated() {
            if index < attributes.count {
                let attr = attributes[index]
                keyView.isHidden = false
                keyView.bind(key: attr.key)
                keyView.frame = attr.visualFrame
                activeViewsByKeyID[attr.key.id] = keyView
            } else {
                keyView.isHidden = true
            }
        }

        CATransaction.commit()
    }

    private func applyCurrentRenderContext() {
        let context = KeyRenderContext(
            shift: controller.shiftState,
            returnKey: controller.returnKeyType,
            theme: controller.theme,
            colorScheme: controller.colorScheme,
            dimLabels: controller.isTrackpadActive
        )
        for (_, keyView) in activeViewsByKeyID {
            keyView.apply(context: context)
        }
    }
}

extension KeyboardGridView: KeyboardTouchControllerDelegate {
    var gridBounds: CGRect { bounds }
    var isLandscapeLayout: Bool { metrics.isLandscape }

    func markTouchDeliveredToGrid(_ touchID: ObjectIdentifier, timestamp: TimeInterval, pointInGrid: CGPoint) -> Double? {
        onGridTouchDelivered?(timestamp, pointInGrid)
        return touchProbe?.markDeliveredToGrid(touchID: touchID)
    }

    func setKeyPressed(_ keyID: KeyID, pressed: Bool) {
        if pressed {
            functionLingerWork.removeValue(forKey: keyID)?.cancel()
            if lingeringCharacterKeyID == keyID {
                characterLingerWork?.cancel()
                characterLingerWork = nil
                lingeringCharacterKeyID = nil
            }
        }
        activeViewsByKeyID[keyID]?.setPressed(pressed)
    }

    func showCallout(for attributes: KeyboardKeyLayoutAttributes) {
        guard let title = attributes.key.displayTitle(
            shift: controller.shiftState,
            returnKey: controller.returnKeyType
        ) else {
            return
        }
        overlayDelegate?.gridView(self, showCalloutText: title, anchorFrameInGrid: attributes.visualFrame)
    }

    func hideCallout() {
        overlayDelegate?.gridViewHideCallout(self)
    }

    func lingerCharacterRelease(keyID: KeyID, duration: TimeInterval) {
        characterLingerWork?.cancel()
        if let previousID = lingeringCharacterKeyID, previousID != keyID {
            activeViewsByKeyID[previousID]?.setPressed(false)
        }
        lingeringCharacterKeyID = keyID
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.characterLingerWork = nil
                if let lingering = self.lingeringCharacterKeyID {
                    self.lingeringCharacterKeyID = nil
                    self.activeViewsByKeyID[lingering]?.setPressed(false)
                }
                self.overlayDelegate?.gridViewHideCallout(self)
            }
        }
        characterLingerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func lingerFunctionKeyRelease(keyID: KeyID, duration: TimeInterval) {
        functionLingerWork.removeValue(forKey: keyID)?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.functionLingerWork.removeValue(forKey: keyID)
                self.activeViewsByKeyID[keyID]?.setPressed(false)
            }
        }
        functionLingerWork[keyID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func cancelLingers() {
        characterLingerWork?.cancel()
        characterLingerWork = nil
        if let keyID = lingeringCharacterKeyID {
            lingeringCharacterKeyID = nil
            activeViewsByKeyID[keyID]?.setPressed(false)
        }
        if !functionLingerWork.isEmpty {
            for (keyID, work) in functionLingerWork {
                work.cancel()
                activeViewsByKeyID[keyID]?.setPressed(false)
            }
            functionLingerWork.removeAll(keepingCapacity: true)
        }
    }

    func showVariants(for attributes: KeyboardKeyLayoutAttributes, options: [String]) {
        overlayDelegate?.gridView(self, showVariants: options, anchorFrameInGrid: attributes.visualFrame)
    }

    func updateVariantSelection(at pointInGrid: CGPoint) -> Bool {
        overlayDelegate?.gridView(self, updateVariantSelectionAt: pointInGrid) ?? false
    }

    func hideVariants() -> String? {
        overlayDelegate?.gridViewHideVariants(self)
    }
}
