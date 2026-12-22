import KeyboardCore
import UIKit

/// Floating key-press preview bubble rendered above both KeyboardAccessoryBar and KeyboardGridView.
final class KeyCalloutView: UIView {
    /// Apple iOS 26/27 floating key pop-up dimensions.
    private static let bubbleHeight: CGFloat = 65.0
    private static let minimumBubbleHeight: CGFloat = 50.0
    private static let extraWidth: CGFloat = 23.33
    private static let neckGap: CGFloat = 3.5

    private let label = UILabel()
    private var lastShadowSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true

        layer.cornerCurve = .continuous
        layer.cornerRadius = 12
        layer.borderWidth = 0.5
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 1)

        label.textAlignment = .center
        label.font = UIFont.systemFont(ofSize: 36.5, weight: .regular)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelFrame = bounds.offsetBy(dx: 0, dy: 0.8)
        if label.frame != labelFrame {
            label.frame = labelFrame
        }
        if bounds.size != lastShadowSize && bounds.width > 0 && bounds.height > 0 {
            lastShadowSize = bounds.size
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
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
        if label.text != text {
            label.text = text
        }

        let popupWidth = max(anchorFrameInParent.width + Self.extraWidth, 54)
        let availableAbove = anchorFrameInParent.minY - Self.neckGap
        let popupHeight = availableAbove >= Self.bubbleHeight
            ? Self.bubbleHeight
            : max(Self.minimumBubbleHeight, availableAbove)
        let rawX = anchorFrameInParent.midX - (popupWidth / 2.0)
        let clampedX = min(max(2, rawX), max(2, parentBounds.width - popupWidth - 2))
        let rawY = anchorFrameInParent.minY - Self.neckGap - popupHeight
        let clampedY = max(0, rawY)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let targetFrame = CGRect(x: clampedX, y: clampedY, width: popupWidth, height: popupHeight)
        if frame != targetFrame {
            frame = targetFrame
        }
        let targetLabelFrame = bounds.offsetBy(dx: 0, dy: 0.8)
        if label.frame != targetLabelFrame {
            label.frame = targetLabelFrame
        }
        if bounds.size != lastShadowSize && bounds.width > 0 && bounds.height > 0 {
            lastShadowSize = bounds.size
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
        isHidden = false
        CATransaction.commit()
    }

    func hide() {
        guard !isHidden else { return }
        isHidden = true
    }
}
