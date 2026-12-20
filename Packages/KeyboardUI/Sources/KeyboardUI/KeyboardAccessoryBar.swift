import KeyboardCore
import UIKit

/// Top ~44pt strip hosting predictive suggestions and a reserved action slot for future dictation.
final class KeyboardAccessoryBar: UIView {
    private let controller: KeyboardController
    private var slotButtons: [UIButton] = []
    private var dividers: [UIView] = []
    private let bottomSeparator = UIView()
    private let trailingActionButton = UIButton(type: .system)

    private var displayedSuggestions: [TextSuggestion] = []
    var onTrailingActionTap: (() -> Void)?

    init(controller: KeyboardController) {
        self.controller = controller
        super.init(frame: .zero)

        for index in 0..<3 {
            let button = UIButton(type: .system)
            button.tag = index
            button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .regular)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 8
            button.addTarget(self, action: #selector(handleSuggestionTap(_:)), for: .touchUpInside)
            addSubview(button)
            slotButtons.append(button)
        }

        for _ in 0..<2 {
            let divider = UIView()
            addSubview(divider)
            dividers.append(divider)
        }

        let micConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        trailingActionButton.setImage(UIImage(systemName: "mic", withConfiguration: micConfig), for: .normal)
        trailingActionButton.accessibilityLabel = "Dictation (coming soon)"
        trailingActionButton.alpha = 0.45
        trailingActionButton.addTarget(self, action: #selector(handleTrailingActionTap), for: .touchUpInside)
        addSubview(trailingActionButton)

        addSubview(bottomSeparator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateProperties() {
        super.updateProperties()

        // iOS 26 Observation automatically tracks ONLY suggestions, theme, and colorScheme here.
        let suggestions = controller.suggestions
        let palette = controller.theme.palette(for: controller.colorScheme)

        displayedSuggestions = suggestions
        bottomSeparator.backgroundColor = palette.accessorySeparator.uiColor
        trailingActionButton.tintColor = palette.suggestionForeground.uiColor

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
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let trailingSlotWidth: CGFloat = 44
        let suggestionsWidth = max(0, bounds.width - trailingSlotWidth - 8)
        let slotWidth = suggestionsWidth / 3.0
        let verticalInset: CGFloat = 6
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
            divider.frame = CGRect(x: x, y: 12, width: 0.5, height: max(0, bounds.height - 24))
        }

        trailingActionButton.frame = CGRect(
            x: bounds.width - trailingSlotWidth - 4,
            y: 0,
            width: trailingSlotWidth,
            height: bounds.height
        )

        bottomSeparator.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
    }

    @objc private func handleSuggestionTap(_ sender: UIButton) {
        let index = sender.tag
        guard displayedSuggestions.indices.contains(index) else { return }
        controller.selectSuggestion(displayedSuggestions[index])
    }

    @objc private func handleTrailingActionTap() {
        onTrailingActionTap?()
    }
}
