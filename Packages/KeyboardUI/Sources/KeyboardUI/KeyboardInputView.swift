import KeyboardCore
import QuartzCore
import UIKit

/// Primary keyboard container view mounted inside UIInputViewController.view (and KeyboardInputViewRepresentable).
/// Conforms to UIInputViewAudioFeedback so UIDevice.current.playInputClick() also works in previews.
public final class KeyboardInputView: UIView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }

    public let controller: KeyboardController
    public let feedbackGenerator: KeyboardFeedbackGenerator
    public let traceRecorder: TouchTraceRecorder
    public let inputModeSwitchButton = UIButton(type: .custom)

    private let solidBackdropView = UIView()
    /// Lazily created ONLY when `rendersSystemBackdrop == true` (in-app previews); never allocated in extensions.
    private var glassBackdropView: UIVisualEffectView?
    private let accessoryBar: KeyboardAccessoryBar
    private let gridView: KeyboardGridView
    private var hitchMonitor: MainThreadHitchMonitor?
    private var touchProbe: TouchProbeGestureRecognizer?
    private let calloutView = KeyCalloutView()
    private let variantsView = KeyVariantsView()

    private struct PendingHitTest {
        let timestamp: TimeInterval
        let wallTime: TimeInterval
        let pointInGrid: CGPoint
        let targetDescription: String
    }

    private var heightConstraint: NSLayoutConstraint?
    private var currentMetrics: KeyboardLayoutMetrics = .portraitPhone
    private var preferredUnfittedMetrics: KeyboardLayoutMetrics = .portraitPhone
    private var globeFrameInGrid: CGRect?
    private var lastHitOtherTimestamp: TimeInterval = -1
    private var lastHitOtherPoint: CGPoint = .zero
    private var lastGridHitTimestamp: TimeInterval = -1
    private var lastGridHitPoint: CGPoint = .zero
    private var pendingGridHits: [PendingHitTest] = []

    /// Active-typing rim guard height (pt) stolen from the bottom of the suggestion strip for Row 1.
    private static let activeTypingStripRimPoints: CGFloat = 8.0

    public var commitOnTouchDown: Bool {
        get { gridView.commitOnTouchDown }
        set { gridView.commitOnTouchDown = newValue }
    }

    public var showsCallouts: Bool {
        get { gridView.showsCallouts }
        set { gridView.showsCallouts = newValue }
    }

    /// Runtime switch enabling/disabling 120Hz hitch monitoring, window touch probing, and trace recording.
    /// When `false`, zero CADisplayLink or diagnostic observer overhead runs.
    public var diagnosticsEnabled: Bool {
        get { traceRecorder.isEnabled }
        set {
            guard traceRecorder.isEnabled != newValue else { return }
            traceRecorder.isEnabled = newValue
            syncDiagnosticsLifecycle()
        }
    }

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
        traceRecorder: TouchTraceRecorder = TouchTraceRecorder(isEnabled: false),
        managesOwnHeight: Bool = true,
        rendersSystemBackdrop: Bool = false
    ) {
        self.controller = controller
        self.feedbackGenerator = feedbackGenerator
        self.traceRecorder = traceRecorder
        self.managesOwnHeight = managesOwnHeight
        self.rendersSystemBackdrop = rendersSystemBackdrop
        self.accessoryBar = KeyboardAccessoryBar(controller: controller, traceRecorder: traceRecorder)
        self.gridView = KeyboardGridView(
            controller: controller,
            feedback: feedbackGenerator,
            traceRecorder: traceRecorder
        )

        super.init(frame: CGRect(x: 0, y: 0, width: 393, height: KeyboardLayoutMetrics.portraitPhone.totalHeight))
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        translatesAutoresizingMaskIntoConstraints = !managesOwnHeight

        controller.traceRecorder = traceRecorder
        accessoryBar.onSuggestionSelectedFeedback = { [weak self] in
            self?.feedbackGenerator.keyPressed()
        }
        gridView.onGridTouchDelivered = { [weak self] timestamp, pointInGrid in
            self?.markPendingHitMatched(timestamp: timestamp, pointInGrid: pointInGrid)
        }

        setupHierarchy()
        syncDiagnosticsLifecycle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Re-attaches the passive touch probe to a higher ancestor view when diagnostics are enabled.
    public func installRootTouchProbe(on rootView: UIView) {
        guard traceRecorder.isEnabled else { return }
        ensureDiagnosticsObjects()
        touchProbe?.attach(to: window ?? rootView)
    }

    /// Releases transient symbol caches on memory pressure.
    public func handleMemoryWarning() {
        gridView.purgeCaches()
        feedbackGenerator.tearDown()
    }

    /// Routes active-typing bottom-8pt strip rim touches AND empty-slot touches above Row 1
    /// straight into `gridView` so fast high taps on Q..P never misfire on suggestions or drop.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let resolved: UIView?
        if bounds.contains(point),
           gridView.isActivelyTyping,
           point.y < gridView.frame.minY,
           point.y >= gridView.frame.minY - Self.activeTypingStripRimPoints {
            // While actively typing (<120ms since last key touch or key held), the bottom 8pt
            // of the suggestion bar belongs to Row 1 even over visible suggestion buttons.
            resolved = gridView
        } else {
            let hit = super.hitTest(point, with: event)
            if hit === self, point.y >= gridView.frame.minY - 16, bounds.contains(point) {
                resolved = gridView
            } else {
                resolved = hit
            }
        }

        if traceRecorder.isEnabled, let event, event.type == .touches, bounds.contains(point) {
            recordHitTestDiagnostics(point: point, event: event, resolved: resolved)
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
        flushExpiredPendingHits(nowWall: CACurrentMediaTime())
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

    private func ensureDiagnosticsObjects() {
        if hitchMonitor == nil {
            hitchMonitor = MainThreadHitchMonitor(traceRecorder: traceRecorder)
        }
        if touchProbe == nil {
            let probe = TouchProbeGestureRecognizer(
                traceRecorder: traceRecorder,
                keyboardInputView: self,
                gridCoordinateView: gridView
            )
            touchProbe = probe
            gridView.touchProbe = probe
        }
    }

    private func syncDiagnosticsLifecycle() {
        if traceRecorder.isEnabled {
            ensureDiagnosticsObjects()
            if let window {
                touchProbe?.attach(to: window)
                hitchMonitor?.start()
            } else {
                touchProbe?.attach(to: self)
            }
        } else {
            hitchMonitor?.stop()
            touchProbe?.detach()
            gridView.touchProbe = nil
            pendingGridHits.removeAll(keepingCapacity: false)
        }
    }

    private func recordHitTestDiagnostics(point: CGPoint, event: UIEvent, resolved: UIView?) {
        let nowWall = CACurrentMediaTime()
        flushExpiredPendingHits(nowWall: nowWall)
        let eventTS = event.timestamp > 0 ? event.timestamp : nowWall
        let pointInGrid = convert(point, to: gridView)

        if resolved === gridView {
            let isDuplicate = abs(eventTS - lastGridHitTimestamp) < 0.002
                && hypot(point.x - lastGridHitPoint.x, point.y - lastGridHitPoint.y) < 1.0
            if !isDuplicate {
                lastGridHitTimestamp = eventTS
                lastGridHitPoint = point
                traceRecorder.recordHitTestTouch()
                pendingGridHits.append(
                    PendingHitTest(
                        timestamp: eventTS,
                        wallTime: nowWall,
                        pointInGrid: pointInGrid,
                        targetDescription: "KeyboardGridView"
                    )
                )
            }
        } else {
            let isDuplicate = abs(eventTS - lastHitOtherTimestamp) < 0.002
                && hypot(point.x - lastHitOtherPoint.x, point.y - lastHitOtherPoint.y) < 1.0
            if !isDuplicate {
                lastHitOtherTimestamp = eventTS
                lastHitOtherPoint = point
                traceRecorder.record(
                    kind: .hitOther,
                    touchID: nil,
                    timestamp: eventTS,
                    point: pointInGrid,
                    detail: "target=\(TouchProbeGestureRecognizer.describeView(resolved))"
                )
            }
        }
    }

    private func markPendingHitMatched(timestamp: TimeInterval, pointInGrid: CGPoint) {
        guard traceRecorder.isEnabled else { return }
        let nowWall = CACurrentMediaTime()
        if let matchIndex = pendingGridHits.firstIndex(where: {
            abs($0.timestamp - timestamp) < 0.06
                && hypot($0.pointInGrid.x - pointInGrid.x, $0.pointInGrid.y - pointInGrid.y) < 28.0
        }) {
            pendingGridHits.remove(at: matchIndex)
        }
        flushExpiredPendingHits(nowWall: nowWall)
    }

    private func flushExpiredPendingHits(nowWall: TimeInterval) {
        guard !pendingGridHits.isEmpty else { return }
        var remaining: [PendingHitTest] = []
        remaining.reserveCapacity(pendingGridHits.count)
        for pending in pendingGridHits {
            if nowWall - pending.wallTime >= 0.08 {
                traceRecorder.record(
                    kind: .unmatchedHit,
                    touchID: nil,
                    timestamp: pending.timestamp,
                    point: pending.pointInGrid,
                    detail: "target=\(pending.targetDescription) no_touchesBegan_in_80ms"
                )
            } else {
                remaining.append(pending)
            }
        }
        pendingGridHits = remaining
    }

    private func setupHierarchy() {
        solidBackdropView.isUserInteractionEnabled = false
        addSubview(solidBackdropView)

        if rendersSystemBackdrop {
            let glass = UIVisualEffectView(effect: UIGlassEffect())
            glass.isUserInteractionEnabled = false
            addSubview(glass)
            glassBackdropView = glass
        }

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
            if let glassBackdropView {
                glassBackdropView.isHidden = false
                glassBackdropView.contentView.backgroundColor = palette.backdrop.uiColor.withAlphaComponent(0.35)
            }
        } else {
            glassBackdropView?.isHidden = true
            solidBackdropView.isHidden = false
            solidBackdropView.backgroundColor = palette.backdrop.uiColor
        }
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            hitchMonitor?.stop()
            touchProbe?.detach()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            if traceRecorder.isEnabled {
                ensureDiagnosticsObjects()
                touchProbe?.attach(to: window)
                hitchMonitor?.start()
            }
            setNeedsUpdateProperties()
            setNeedsLayout()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let isCompactHeight = traitCollection.verticalSizeClass == .compact
        let screenSize = window?.windowScene?.screen.bounds.size
        let preferredMetrics = KeyboardLayoutMetrics.metrics(
            forWidth: bounds.width,
            isCompactHeight: isCompactHeight,
            screenSize: screenSize
        )
        if preferredMetrics != preferredUnfittedMetrics {
            preferredUnfittedMetrics = preferredMetrics
            if let heightConstraint, heightConstraint.constant != preferredMetrics.totalHeight {
                UIView.performWithoutAnimation {
                    heightConstraint.constant = preferredMetrics.totalHeight
                }
            }
        }

        // If the host grants less height than requested (e.g. Spotlight), scale cleanly so Row 4 never clips.
        let effectiveMetrics = preferredMetrics.fitted(toHeight: bounds.height)
        if effectiveMetrics != currentMetrics {
            currentMetrics = effectiveMetrics
            gridView.metrics = effectiveMetrics
        }

        solidBackdropView.frame = bounds
        glassBackdropView?.frame = bounds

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
        let traceEnabled = traceRecorder.isEnabled
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("Callout") : nil
        let start = traceEnabled ? CACurrentMediaTime() : 0
        let anchorInSelf = gridView.convert(anchorFrameInGrid, to: self)
        calloutView.show(
            text: text,
            anchorFrameInParent: anchorInSelf,
            parentBounds: bounds,
            theme: controller.theme,
            colorScheme: controller.colorScheme
        )
        if let signpost {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            KeyboardSignpost.signposter.endInterval("Callout", signpost)
            traceRecorder.recordLatency(category: .callout, durationMs: durationMs, timestamp: start, detail: "show")
        }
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
