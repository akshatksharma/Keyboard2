import KeyboardCore
import UIKit

/// Floating key-press preview bubble rendered above both KeyboardAccessoryBar and KeyboardGridView.
final class KeyCalloutView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true

        layer.cornerCurve = .continuous
        layer.cornerRadius = 10
        layer.borderWidth = 0.5
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 3)

        label.textAlignment = .center
        label.font = UIFont.systemFont(ofSize: 32, weight: .regular)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func show(
        text: String,
        anchorFrameInParent: CGRect,
        parentBounds: CGRect,
        theme: KeyboardTheme,
        colorScheme: KeyboardColorScheme
    ) {
        let palette = theme.palette(for: colorScheme)
        backgroundColor = palette.calloutBackground.uiColor
        layer.borderColor = palette.calloutBorder.uiColor.cgColor
        label.textColor = palette.calloutForeground.uiColor
        label.text = text

        let popupWidth = max(anchorFrameInParent.width + 18, 52)
        let popupHeight: CGFloat = 54
        let rawX = anchorFrameInParent.midX - (popupWidth / 2.0)
        let clampedX = min(max(4, rawX), max(4, parentBounds.width - popupWidth - 4))
        let rawY = anchorFrameInParent.minY - popupHeight - 6
        let clampedY = max(2, rawY)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = CGRect(x: clampedX, y: clampedY, width: popupWidth, height: popupHeight)
        label.frame = bounds
        isHidden = false
        CATransaction.commit()
    }

    func hide() {
        guard !isHidden else { return }
        isHidden = true
    }
}
