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

        let signpost = KeyboardSignpost.signposter.beginInterval("GridLayout")
        let start = CACurrentMediaTime()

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

        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("GridLayout", signpost)
        traceRecorder.recordLatency(category: .gridLayout, durationMs: durationMs, timestamp: start)
    }

    override func updateProperties() {
        super.updateProperties()
        // Visual state ONLY: shiftState, returnKeyType, theme, colorScheme, isTrackpadActive.
        // Changing these updates labels/colors with ZERO layout pass on KeyboardGridView.
        let signpost = KeyboardSignpost.signposter.beginInterval("GridUpdateProperties")
        let start = CACurrentMediaTime()
        applyCurrentRenderContext()
        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("GridUpdateProperties", signpost)
        traceRecorder.recordLatency(category: .gridProps, durationMs: durationMs, timestamp: start)
    }

    func cancelActiveTouches() {
        touchRecognizer.cancelTracking()
        touchController.cancelAllTouches()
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

    func markTouchDeliveredToGrid(_ touchID: ObjectIdentifier, timestamp: TimeInterval, pointInGrid: CGPoint) -> Double? {
        onGridTouchDelivered?(timestamp, pointInGrid)
        return touchProbe?.markDeliveredToGrid(touchID: touchID)
    }

    func setKeyPressed(_ keyID: KeyID, pressed: Bool) {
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
