import KeyboardCore
import QuartzCore
import UIKit

/// Primary keyboard container view mounted inside UIInputViewController.view (and KeyboardInputViewRepresentable).
/// Conforms to UIInputViewAudioFeedback so UIDevice.current.playInputClick() works natively.
public final class KeyboardInputView: UIView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }

    public let controller: KeyboardController
    public let feedbackGenerator: KeyboardFeedbackGenerator
    public let traceRecorder: TouchTraceRecorder
    public let inputModeSwitchButton = UIButton(type: .custom)

    private let solidBackdropView = UIView()
    private let glassBackdropView: UIVisualEffectView
    private let accessoryBar: KeyboardAccessoryBar
    private let gridView: KeyboardGridView
    private let hitchMonitor: MainThreadHitchMonitor
    private var touchProbe: TouchProbeGestureRecognizer!
    private let calloutView = KeyCalloutView()
    private let variantsView = KeyVariantsView()

    private var heightConstraint: NSLayoutConstraint?
    private var currentMetrics: KeyboardLayoutMetrics = .portraitPhone
    private var globeFrameInGrid: CGRect?
    private var lastHitOtherTimestamp: TimeInterval = -1
    private var lastHitOtherPoint: CGPoint = .zero

    public var onDictationButtonTap: (() -> Void)? {
        didSet {
            accessoryBar.onTrailingActionTap = onDictationButtonTap
        }
    }

    public var onDebugTraceTap: (() -> Void)? {
        didSet {
            accessoryBar.onDebugTraceTap = onDebugTraceTap
        }
    }

    public var onDebugTraceLongPress: (() -> Void)? {
        didSet {
            accessoryBar.onDebugTraceLongPress = onDebugTraceLongPress
        }
    }

    private let managesOwnHeight: Bool
    private let rendersSystemBackdrop: Bool

    public init(
        controller: KeyboardController,
        feedbackGenerator: KeyboardFeedbackGenerator = KeyboardFeedbackGenerator(),
        traceRecorder: TouchTraceRecorder = TouchTraceRecorder(),
        managesOwnHeight: Bool = true,
        rendersSystemBackdrop: Bool = false
    ) {
        self.controller = controller
        self.feedbackGenerator = feedbackGenerator
        self.traceRecorder = traceRecorder
        self.managesOwnHeight = managesOwnHeight
        self.rendersSystemBackdrop = rendersSystemBackdrop
        self.glassBackdropView = UIVisualEffectView(effect: UIGlassEffect())
        self.accessoryBar = KeyboardAccessoryBar(controller: controller, traceRecorder: traceRecorder)
        self.gridView = KeyboardGridView(
            controller: controller,
            feedback: feedbackGenerator,
            traceRecorder: traceRecorder
        )
        self.hitchMonitor = MainThreadHitchMonitor(traceRecorder: traceRecorder)

        super.init(frame: CGRect(x: 0, y: 0, width: 393, height: KeyboardLayoutMetrics.portraitPhone.totalHeight))
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        translatesAutoresizingMaskIntoConstraints = !managesOwnHeight

        let probe = TouchProbeGestureRecognizer(
            traceRecorder: traceRecorder,
            keyboardInputView: self,
            gridCoordinateView: self.gridView
        )
        self.touchProbe = probe
        controller.traceRecorder = traceRecorder
        gridView.touchProbe = probe
        probe.attach(to: self)

        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Re-attaches the passive touch probe to a higher ancestor view (such as UIInputViewController.view);
    /// once moved into a window, didMoveToWindow automatically promotes it to window-level capture.
    public func installRootTouchProbe(on rootView: UIView) {
        touchProbe.attach(to: window ?? rootView)
    }

    /// Routes empty-slot touches just above the top key row (within 16pt) down into gridView
    /// so fast high taps on Q..P aren't dropped by the accessory bar.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        let resolved: UIView?
        if hit === self, point.y >= gridView.frame.minY - 16, bounds.contains(point) {
            resolved = gridView
        } else {
            resolved = hit
        }

        if let event, event.type == .touches, resolved !== gridView, bounds.contains(point) {
            let isDuplicate = abs(event.timestamp - lastHitOtherTimestamp) < 0.001
                && hypot(point.x - lastHitOtherPoint.x, point.y - lastHitOtherPoint.y) < 0.5
            if !isDuplicate {
                lastHitOtherTimestamp = event.timestamp
                lastHitOtherPoint = point
                let pointInGrid = convert(point, to: gridView)
                traceRecorder.record(
                    kind: .hitOther,
                    touchID: nil,
                    timestamp: event.timestamp > 0 ? event.timestamp : CACurrentMediaTime(),
                    point: pointInGrid,
                    detail: "target=\(TouchProbeGestureRecognizer.describeView(resolved))"
                )
            }
        }

        return resolved
    }

    public func showAccessoryStatus(_ message: String) {
        accessoryBar.showTransientStatus(message)
    }

    public func formattedTraceReport(
        hasFullAccess: Bool? = nil,
        hostContextTail: String? = nil
    ) -> String {
        let recognizers = TouchProbeGestureRecognizer.describeAncestorRecognizers(from: gridView)
        let viewChain = TouchProbeGestureRecognizer.describeMultiTouchChain(from: gridView)
        return traceRecorder.formattedReport(
            gridSize: gridView.bounds.size,
            plane: controller.plane,
            hasFullAccess: hasFullAccess,
            viewMultiTouchSummary: viewChain,
            recognizers: recognizers,
            hostContextTail: hostContextTail
        )
    }

    private func setupHierarchy() {
        solidBackdropView.isUserInteractionEnabled = false
        glassBackdropView.isUserInteractionEnabled = false
        addSubview(solidBackdropView)
        addSubview(glassBackdropView)

        addSubview(accessoryBar)

        gridView.overlayDelegate = self
        addSubview(gridView)

        // Transparent overlay button positioned on top of the globe key so UIKit's
        // handleInputModeList(from:with:) receives native tap + long-press UIEvents.
        inputModeSwitchButton.backgroundColor = .clear
        inputModeSwitchButton.accessibilityLabel = "Next Keyboard"
        inputModeSwitchButton.isHidden = true
        addSubview(inputModeSwitchButton)

        // Popups sit at top z-order above BOTH accessoryBar and gridView so top-row keys never clip.
        addSubview(calloutView)
        addSubview(variantsView)

        if managesOwnHeight {
            let constraint = heightAnchor.constraint(equalToConstant: currentMetrics.totalHeight)
            constraint.priority = UILayoutPriority(999)
            constraint.isActive = true
            heightConstraint = constraint
        }
    }

    public func cancelActiveTouches() {
        gridView.cancelActiveTouches()
    }

    // MARK: - iOS 26 Observation-Tracked Updates

    public override func updateProperties() {
        super.updateProperties()

        let theme = controller.theme
        let palette = theme.palette(for: controller.colorScheme)

        if theme.usesLiquidGlassBackdrop {
            // Inside the system keyboard extension, iOS 26 already provides the seamless
            // rounded-top Liquid Glass sheet behind our view AND the bottom chin.
            // Only render our own UIGlassEffect backdrop inside in-app previews.
            solidBackdropView.isHidden = true
            glassBackdropView.isHidden = !rendersSystemBackdrop
            if rendersSystemBackdrop {
                glassBackdropView.contentView.backgroundColor = palette.backdrop.uiColor.withAlphaComponent(0.35)
            }
        } else {
            glassBackdropView.isHidden = true
            solidBackdropView.isHidden = false
            solidBackdropView.backgroundColor = palette.backdrop.uiColor
        }
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            hitchMonitor.stop()
            touchProbe.detach()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            touchProbe.attach(to: window)
            hitchMonitor.start()
            setNeedsUpdateProperties()
            setNeedsLayout()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let isCompactHeight = traitCollection.verticalSizeClass == .compact
        let desiredMetrics = KeyboardLayoutMetrics.metrics(
            forWidth: bounds.width,
            isCompactHeight: isCompactHeight
        )
        if desiredMetrics != currentMetrics {
            currentMetrics = desiredMetrics
            gridView.metrics = desiredMetrics
            heightConstraint?.constant = desiredMetrics.totalHeight
        }

        solidBackdropView.frame = bounds
        glassBackdropView.frame = bounds

        accessoryBar.frame = CGRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: currentMetrics.accessoryBarHeight
        )

        gridView.frame = CGRect(
            x: 0,
            y: currentMetrics.accessoryBarHeight,
            width: bounds.width,
            height: max(0, bounds.height - currentMetrics.accessoryBarHeight)
        )

        updateGlobeButtonFrame()
    }

    private func updateGlobeButtonFrame() {
        if let globeFrameInGrid, controller.needsGlobeKey {
            inputModeSwitchButton.isHidden = false
            inputModeSwitchButton.frame = gridView.convert(globeFrameInGrid, to: self)
        } else {
            inputModeSwitchButton.isHidden = true
        }
    }
}

extension KeyboardInputView: KeyboardGridOverlayDelegate {
    func gridView(_ gridView: KeyboardGridView, didUpdateGlobeHitFrame frame: CGRect?) {
        globeFrameInGrid = frame
        updateGlobeButtonFrame()
    }

    func gridView(_ gridView: KeyboardGridView, showCalloutText text: String, anchorFrameInGrid: CGRect) {
        let signpost = KeyboardSignpost.signposter.beginInterval("Callout")
        let start = CACurrentMediaTime()
        let anchorInSelf = gridView.convert(anchorFrameInGrid, to: self)
        calloutView.show(
            text: text,
            anchorFrameInParent: anchorInSelf,
            parentBounds: bounds,
            theme: controller.theme,
            colorScheme: controller.colorScheme
        )
        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("Callout", signpost)
        traceRecorder.recordLatency(category: .callout, durationMs: durationMs, timestamp: start, detail: "show")
    }

    func gridViewHideCallout(_ gridView: KeyboardGridView) {
        calloutView.hide()
    }

    func gridView(_ gridView: KeyboardGridView, showVariants options: [String], anchorFrameInGrid: CGRect) {
        let anchorInSelf = gridView.convert(anchorFrameInGrid, to: self)
        variantsView.show(
            options: options,
            anchorFrameInParent: anchorInSelf,
            parentBounds: bounds,
            theme: controller.theme,
            colorScheme: controller.colorScheme
        )
    }

    func gridView(_ gridView: KeyboardGridView, updateVariantSelectionAt pointInGrid: CGPoint) -> Bool {
        let pointInSelf = gridView.convert(pointInGrid, to: self)
        return variantsView.updateSelection(forPointInParent: pointInSelf)
    }

    func gridViewHideVariants(_ gridView: KeyboardGridView) -> String? {
        let selected = variantsView.selectedText
        variantsView.hide()
        return selected
    }
}
