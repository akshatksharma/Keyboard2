import KeyboardCore
import UIKit

struct KeyRenderContext: Equatable {
    let shift: ShiftState
    let returnKey: ReturnKeyKind
    let theme: KeyboardTheme
    let colorScheme: KeyboardColorScheme
    let dimLabels: Bool
}

/// Lightweight pooled keycap view using manual frame layout (zero Auto Layout churn on Shift).
final class KeyboardKeyView: UIView {
    private let titleLabel = UILabel()
    private let iconView = UIImageView()

    private(set) var key: KeyboardKey?
    private var currentKeyColors: KeyboardTheme.KeyConfiguration?
    private var isPressedState: Bool = false
    private var verticalLabelOffset: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 0.75)
        layer.shadowRadius = 1.5
        layer.shadowOpacity = 1

        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        titleLabel.baselineAdjustment = .alignCenters
        addSubview(titleLabel)

        iconView.contentMode = .center
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Cache shadowPath so Core Animation never re-rasterizes shadows dynamically.
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: layer.cornerRadius
        ).cgPath

        titleLabel.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: verticalLabelOffset)
        iconView.frame = bounds
    }

    func bind(key: KeyboardKey) {
        if self.key != key {
            self.key = key
            isPressedState = false
        }
    }

    func apply(context: KeyRenderContext) {
        guard let key else { return }

        let isActiveModifier = (key.action == .shift && context.shift.isShifted)
        let isProminentReturn = (key.action == .return && context.returnKey.isProminent)

        let colors = context.theme.keyConfiguration(
            for: key.role,
            isProminentReturn: isProminentReturn,
            isActiveModifier: isActiveModifier,
            colorScheme: context.colorScheme
        )
        currentKeyColors = colors

        if layer.cornerRadius != context.theme.keyCornerRadius {
            layer.cornerRadius = context.theme.keyCornerRadius
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }

        layer.backgroundColor = (isPressedState ? colors.pressedBackground : colors.background).uiColor.cgColor
        layer.shadowColor = colors.shadow.uiColor.cgColor

        let contentAlpha: CGFloat = context.dimLabels ? 0.0 : 1.0
        let foreground = colors.foreground.uiColor

        if let symbolName = key.systemImageName(shift: context.shift, returnKey: context.returnKey) {
            titleLabel.isHidden = true
            iconView.isHidden = false
            iconView.tintColor = foreground
            iconView.alpha = contentAlpha

            let pointSize: CGFloat = (key.action == .return) ? 17 : 19
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            iconView.image = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
        } else {
            iconView.isHidden = true
            titleLabel.isHidden = false
            titleLabel.textColor = foreground
            titleLabel.alpha = contentAlpha
            titleLabel.font = font(for: key, shift: context.shift)

            let title = key.displayTitle(shift: context.shift, returnKey: context.returnKey)
            if titleLabel.text != title {
                titleLabel.text = title
            }

            // Subtle optical centering for lowercase letters without triggering layoutSubviews.
            let desiredOffset: CGFloat = if case .character = key.action, !context.shift.isShifted {
                -1.0
            } else {
                0.0
            }
            if verticalLabelOffset != desiredOffset {
                verticalLabelOffset = desiredOffset
                titleLabel.frame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: desiredOffset)
            }
        }
    }

    /// Imperative zero-latency highlight toggled directly on touchesBegan / touchesEnded.
    func setPressed(_ pressed: Bool) {
        guard isPressedState != pressed else { return }
        isPressedState = pressed
        guard let colors = currentKeyColors else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = (pressed ? colors.pressedBackground : colors.background).uiColor.cgColor
        CATransaction.commit()
    }

    private func font(for key: KeyboardKey, shift: ShiftState) -> UIFont {
        switch key.action {
        case .character:
            UIFont.systemFont(ofSize: shift.isShifted ? 21 : 23, weight: .regular)
        case .symbol:
            UIFont.systemFont(ofSize: 21, weight: .regular)
        case .planeSwitch, .return:
            UIFont.systemFont(ofSize: 16, weight: .medium)
        case .space, .shift, .backspace, .globe:
            UIFont.systemFont(ofSize: 16, weight: .regular)
        }
    }
}
