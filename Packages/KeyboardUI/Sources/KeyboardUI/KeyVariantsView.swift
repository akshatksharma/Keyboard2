import KeyboardCore
import UIKit

/// Floating horizontal selector for long-press diacritics and URL TLD variants.
final class KeyVariantsView: UIView {
    private var optionLabels: [UILabel] = []
    private(set) var options: [String] = []
    private(set) var selectedIndex: Int = 0
    private var cellWidth: CGFloat = 38
    private var horizontalPadding: CGFloat = 6
    private var highlightColor: UIColor = .systemBlue
    private var normalTextColor: UIColor = .label
    private var selectedTextColor: UIColor = .white

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true

        layer.cornerCurve = .continuous
        layer.cornerRadius = 10
        layer.borderWidth = 0.5
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.24
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 4)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectedText: String? {
        guard options.indices.contains(selectedIndex) else { return nil }
        return options[selectedIndex]
    }

    func show(
        options: [String],
        anchorFrameInParent: CGRect,
        parentBounds: CGRect,
        theme: KeyboardTheme,
        colorScheme: KeyboardColorScheme
    ) {
        guard !options.isEmpty else { return }
        self.options = options

        let palette = theme.palette(for: colorScheme)
        backgroundColor = palette.calloutBackground.uiColor
        layer.borderColor = palette.calloutBorder.uiColor.cgColor
        normalTextColor = palette.calloutForeground.uiColor
        highlightColor = palette.primaryActionKey.background.uiColor
        selectedTextColor = palette.primaryActionKey.foreground.uiColor

        let maxAllowedWidth = max(120, parentBounds.width - 12)
        let isLongOptions = options.contains { $0.count > 1 }
        let idealCellWidth: CGFloat = isLongOptions ? 54 : 38
        horizontalPadding = 6
        let desiredTotalWidth = (CGFloat(options.count) * idealCellWidth) + (horizontalPadding * 2)
        let totalWidth = min(desiredTotalWidth, maxAllowedWidth)
        cellWidth = (totalWidth - (horizontalPadding * 2)) / CGFloat(options.count)

        let popupHeight: CGFloat = 48
        let rawX = anchorFrameInParent.midX - (totalWidth / 2.0)
        let clampedX = min(max(6, rawX), max(6, parentBounds.width - totalWidth - 6))
        let clampedY = max(2, anchorFrameInParent.minY - popupHeight - 8)

        ensureLabelPool(count: options.count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = CGRect(x: clampedX, y: clampedY, width: totalWidth, height: popupHeight)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath

        for (index, label) in optionLabels.enumerated() {
            if index < options.count {
                label.isHidden = false
                label.text = options[index]
                label.font = UIFont.systemFont(ofSize: isLongOptions ? 15 : 22, weight: .regular)
                label.frame = CGRect(
                    x: horizontalPadding + (CGFloat(index) * cellWidth),
                    y: 5,
                    width: cellWidth,
                    height: popupHeight - 10
                )
            } else {
                label.isHidden = true
            }
        }

        // Start selection on the cell closest to the pressed key's horizontal center.
        let localAnchorX = anchorFrameInParent.midX - clampedX
        selectedIndex = index(forLocalX: localAnchorX)
        updateSelectionAppearance()
        isHidden = false
        CATransaction.commit()
    }

    @discardableResult
    func updateSelection(forPointInParent point: CGPoint) -> Bool {
        guard !isHidden, !options.isEmpty else { return false }
        let localX = point.x - frame.minX
        let newIndex = index(forLocalX: localX)
        guard newIndex != selectedIndex else { return false }
        selectedIndex = newIndex
        updateSelectionAppearance()
        return true
    }

    func hide() {
        guard !isHidden else { return }
        isHidden = true
        options = []
    }

    private func index(forLocalX localX: CGFloat) -> Int {
        guard !options.isEmpty, cellWidth > 0 else { return 0 }
        let raw = Int(floor((localX - horizontalPadding) / cellWidth))
        return min(max(0, raw), options.count - 1)
    }

    private func ensureLabelPool(count: Int) {
        while optionLabels.count < count {
            let label = UILabel()
            label.textAlignment = .center
            label.layer.cornerCurve = .continuous
            label.layer.cornerRadius = 7
            label.clipsToBounds = true
            addSubview(label)
            optionLabels.append(label)
        }
    }

    private func updateSelectionAppearance() {
        for index in 0..<options.count {
            let label = optionLabels[index]
            let isSelected = (index == selectedIndex)
            label.backgroundColor = isSelected ? highlightColor : .clear
            label.textColor = isSelected ? selectedTextColor : normalTextColor
        }
    }
}
