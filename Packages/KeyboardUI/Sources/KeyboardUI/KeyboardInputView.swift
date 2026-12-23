import KeyboardCore
import UIKit

/// Primary keyboard container view mounted inside UIInputViewController.view (and KeyboardInputViewRepresentable).
/// Conforms to UIInputViewAudioFeedback so UIDevice.current.playInputClick() also works in previews.
public final class KeyboardInputView: UIView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }

    public let controller: KeyboardController
    public let feedbackGenerator: KeyboardFeedbackGenerator
    public let inputModeSwitchButton = UIButton(type: .custom)

    private let solidBackdropView = UIView()
    /// Lazily created ONLY when `rendersSystemBackdrop == true` (in-app previews); never allocated in extensions.
    private var glassBackdropView: UIVisualEffectView?
    private let accessoryBar: KeyboardAccessoryBar
    private let gridView: KeyboardGridView
    private let calloutView = KeyCalloutView()
    private let variantsView = KeyVariantsView()

    private var heightConstraint: NSLayoutConstraint?
    private var currentMetrics: KeyboardLayoutMetrics = .portraitPhone
    private var preferredUnfittedMetrics: KeyboardLayoutMetrics = .portraitPhone
    private var globeFrameInGrid: CGRect?

    /// Active-typing rim guard height (pt) stolen from the bottom of the suggestion strip for Row 1.
    private static let activeTypingStripRimPoints: CGFloat = 8.0

    public var onDictationButtonTap: (() -> Void)? {
        didSet {
            accessoryBar.onTrailingActionTap = onDictationButtonTap
        }
    }

    /// Opt-in live dynamic tap-zone overlay for Live Preview debugging (default off).
    public var showsHitZoneOverlay: Bool {
        get { gridView.showsHitZoneOverlay }
        set { gridView.showsHitZoneOverlay = newValue }
    }

    private let managesOwnHeight: Bool
    private let rendersSystemBackdrop: Bool

    public init(
        controller: KeyboardController,
        feedbackGenerator: KeyboardFeedbackGenerator = KeyboardFeedbackGenerator(),
        managesOwnHeight: Bool = true,
        rendersSystemBackdrop: Bool = false
    ) {
        self.controller = controller
        self.feedbackGenerator = feedbackGenerator
        self.managesOwnHeight = managesOwnHeight
        self.rendersSystemBackdrop = rendersSystemBackdrop
        self.accessoryBar = KeyboardAccessoryBar(controller: controller)
        self.gridView = KeyboardGridView(
            controller: controller,
            feedback: feedbackGenerator
        )

        super.init(frame: CGRect(x: 0, y: 0, width: 393, height: KeyboardLayoutMetrics.portraitPhone.totalHeight))
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        translatesAutoresizingMaskIntoConstraints = !managesOwnHeight

        accessoryBar.onSuggestionSelectedFeedback = { [weak self] in
            self?.feedbackGenerator.keyPressed()
        }

        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Releases transient symbol caches and stops Core Haptics on memory pressure.
    public func handleMemoryWarning() {
        gridView.purgeCaches()
        feedbackGenerator.tearDown()
    }

    /// Routes active-typing bottom-8pt strip rim touches AND empty-slot touches above Row 1
    /// straight into `gridView` so fast high taps on Q..P never misfire on suggestions or drop.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if bounds.contains(point),
           gridView.isActivelyTyping,
           point.y < gridView.frame.minY,
           point.y >= gridView.frame.minY - Self.activeTypingStripRimPoints {
            return gridView
        }

        let hit = super.hitTest(point, with: event)
        if hit === self, point.y >= gridView.frame.minY - 16, bounds.contains(point) {
            return gridView
        }
        return hit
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

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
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
        let anchorInSelf = gridView.convert(anchorFrameInGrid, to: self)
        calloutView.show(
            text: text,
            anchorFrameInParent: anchorInSelf,
            parentBounds: bounds,
            theme: controller.theme,
            colorScheme: controller.colorScheme
        )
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
