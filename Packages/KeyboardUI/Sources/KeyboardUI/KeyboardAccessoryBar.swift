import KeyboardCore
import QuartzCore
import UIKit

/// Top ~40pt strip hosting predictive suggestions, a reserved dictation slot,
/// and an optional debug trace export button. Empty areas pass touches through
/// so slight upward overshoot on the top letter row never drops a keystroke.
final class KeyboardAccessoryBar: UIView {
    private let controller: KeyboardController
    private weak var traceRecorder: TouchTraceRecorder?
    private var slotButtons: [UIButton] = []
    private var dividers: [UIView] = []
    private let bottomSeparator = UIView()
    private let trailingActionButton = UIButton(type: .system)
    private let debugTraceButton = UIButton(type: .system)
    private let statusBannerLabel = UILabel()

    private var displayedSuggestions: [TextSuggestion] = []
    private var statusClearWork: DispatchWorkItem?

    var onTrailingActionTap: (() -> Void)?
    var onDebugTraceTap: (() -> Void)? {
        didSet { updateDebugButtonVisibility() }
    }
    var onDebugTraceLongPress: (() -> Void)? {
        didSet { updateDebugButtonVisibility() }
    }
    var onSuggestionSelectedFeedback: (() -> Void)?

    init(controller: KeyboardController, traceRecorder: TouchTraceRecorder? = nil) {
        self.controller = controller
        self.traceRecorder = traceRecorder
        super.init(frame: .zero)

        for index in 0..<3 {
            let button = UIButton(type: .system)
            button.tag = index
            button.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .regular)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 8
            button.addTarget(self, action: #selector(handleSuggestionTap(_:)), for: .touchUpInside)
            addSubview(button)
            slotButtons.append(button)
        }

        for _ in 0..<2 {
            let divider = UIView()
            divider.isUserInteractionEnabled = false
            addSubview(divider)
            dividers.append(divider)
        }

        let bugConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        debugTraceButton.setImage(UIImage(systemName: "ant", withConfiguration: bugConfig), for: .normal)
        debugTraceButton.accessibilityLabel = "Copy Touch Trace"
        debugTraceButton.alpha = 0.55
        debugTraceButton.isHidden = true
        debugTraceButton.addTarget(self, action: #selector(handleDebugTraceTap), for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDebugTraceLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        debugTraceButton.addGestureRecognizer(longPress)
        addSubview(debugTraceButton)

        let micConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        trailingActionButton.setImage(UIImage(systemName: "mic", withConfiguration: micConfig), for: .normal)
        trailingActionButton.accessibilityLabel = "Dictation (coming soon)"
        trailingActionButton.alpha = 0.45
        trailingActionButton.addTarget(self, action: #selector(handleTrailingActionTap), for: .touchUpInside)
        addSubview(trailingActionButton)

        statusBannerLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        statusBannerLabel.textAlignment = .center
        statusBannerLabel.isUserInteractionEnabled = false
        statusBannerLabel.isHidden = true
        addSubview(statusBannerLabel)

        bottomSeparator.isUserInteractionEnabled = false
        addSubview(bottomSeparator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Pass empty-space touches through to KeyboardInputView -> KeyboardGridView so high taps on Q..P aren't dropped.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let candidate = super.hitTest(point, with: event)
        if candidate === self {
            return nil
        }
        return candidate
    }

    func showTransientStatus(_ message: String) {
        statusClearWork?.cancel()
        statusBannerLabel.text = message
        statusBannerLabel.isHidden = false
        for button in slotButtons { button.alpha = 0 }
        for divider in dividers { divider.alpha = 0 }

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.statusClearWork = nil
                self.statusBannerLabel.isHidden = true
                for button in self.slotButtons { button.alpha = 1 }
                for divider in self.dividers { divider.alpha = 1 }
            }
        }
        statusClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    override func updateProperties() {
        super.updateProperties()
        let traceEnabled = traceRecorder?.isEnabled == true
        let signpost = traceEnabled ? KeyboardSignpost.signposter.beginInterval("BarUpdateProperties") : nil
        let start = traceEnabled ? CACurrentMediaTime() : 0

        // iOS 26 Observation automatically tracks ONLY suggestions, theme, and colorScheme here.
        let suggestions = controller.suggestions
        let palette = controller.theme.palette(for: controller.colorScheme)

        displayedSuggestions = suggestions
        bottomSeparator.backgroundColor = palette.accessorySeparator.uiColor
        trailingActionButton.tintColor = palette.suggestionForeground.uiColor
        debugTraceButton.tintColor = palette.suggestionForeground.uiColor
        statusBannerLabel.textColor = palette.suggestionForeground.uiColor

        let foreground = palette.suggestionForeground.uiColor
        let highlightBackground = palette.suggestionHighlightBackground.uiColor
        let verticalDividerColor = foreground.withAlphaComponent(0.14)

        for divider in dividers {
            divider.backgroundColor = verticalDividerColor
            divider.isHidden = suggestions.count < 2
        }

        for (index, button) in slotButtons.enumerated() {
            if index < suggestions.count {
                let suggestion = suggestions[index]
                button.isHidden = false
                button.setTitle(suggestion.text, for: .normal)
                button.setTitleColor(foreground, for: .normal)
                button.backgroundColor = suggestion.isAutocorrect ? highlightBackground : .clear
            } else {
                button.isHidden = true
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
            }
        }

        if let signpost {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            KeyboardSignpost.signposter.endInterval("BarUpdateProperties", signpost)
            traceRecorder?.recordLatency(category: .barProps, durationMs: durationMs, timestamp: start)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let trailingSlotWidth: CGFloat = 40
        let debugSlotWidth: CGFloat = debugTraceButton.isHidden ? 0 : 34
        let rightReserved = trailingSlotWidth + debugSlotWidth + 6
        let suggestionsWidth = max(0, bounds.width - rightReserved - 6)
        let slotWidth = suggestionsWidth / 3.0
        let verticalInset: CGFloat = 5
        let buttonHeight = max(0, bounds.height - (verticalInset * 2))

        for (index, button) in slotButtons.enumerated() {
            let x = 4 + (CGFloat(index) * slotWidth)
            button.frame = CGRect(
                x: x + 4,
                y: verticalInset,
                width: max(0, slotWidth - 8),
                height: buttonHeight
            )
        }

        for (index, divider) in dividers.enumerated() {
            let x = 4 + (CGFloat(index + 1) * slotWidth)
            divider.frame = CGRect(x: x, y: 11, width: 0.5, height: max(0, bounds.height - 22))
        }

        statusBannerLabel.frame = CGRect(x: 8, y: 0, width: max(0, suggestionsWidth), height: bounds.height)

        trailingActionButton.frame = CGRect(
            x: bounds.width - trailingSlotWidth - 4,
            y: 0,
            width: trailingSlotWidth,
            height: bounds.height
        )

        if !debugTraceButton.isHidden {
            debugTraceButton.frame = CGRect(
                x: trailingActionButton.frame.minX - debugSlotWidth,
                y: 0,
                width: debugSlotWidth,
                height: bounds.height
            )
        }

        bottomSeparator.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
    }

    private func updateDebugButtonVisibility() {
        let shouldShow = (onDebugTraceTap != nil || onDebugTraceLongPress != nil)
        if debugTraceButton.isHidden == shouldShow {
            debugTraceButton.isHidden = !shouldShow
            setNeedsLayout()
        }
    }

    @objc private func handleSuggestionTap(_ sender: UIButton) {
        let index = sender.tag
        guard displayedSuggestions.indices.contains(index) else { return }
        onSuggestionSelectedFeedback?()
        controller.selectSuggestion(displayedSuggestions[index])
    }

    @objc private func handleTrailingActionTap() {
        onTrailingActionTap?()
    }

    @objc private func handleDebugTraceTap() {
        onDebugTraceTap?()
    }

    @objc private func handleDebugTraceLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        onDebugTraceLongPress?()
    }
}
