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

    private struct SymbolCacheKey: Hashable {
        let name: String
        let isReturn: Bool
    }

    private static var symbolImageCache: [SymbolCacheKey: UIImage] = [:]

    private static let lowercaseLetterFont = UIFont.systemFont(ofSize: 24.5, weight: .regular)
    private static let uppercaseLetterFont = UIFont.systemFont(ofSize: 21.0, weight: UIFont.Weight(rawValue: 0.12))
    private static let symbolFont = UIFont.systemFont(ofSize: 21.5, weight: UIFont.Weight(rawValue: 0.08))
    private static let actionFont = UIFont.systemFont(ofSize: 17.0, weight: .medium)
    private static let regularControlFont = UIFont.systemFont(ofSize: 16.5, weight: .regular)
    private static let returnSymbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
    private static let controlSymbolConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)

    private(set) var key: KeyboardKey?
    private var lastAppliedContext: KeyRenderContext?
    private var lastAppliedKeyID: KeyID?
    private var currentKeyColors: KeyboardTheme.KeyConfiguration?
    private var isPressedState: Bool = false
    private var verticalLabelOffset: CGFloat = 0
    private var lastShadowSize: CGSize = .zero
    private var lastShadowRadius: CGFloat = -1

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
        updateShadowPathIfNeeded()

        let targetTitleFrame = bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: verticalLabelOffset)
        if titleLabel.frame != targetTitleFrame {
            titleLabel.frame = targetTitleFrame
        }
        if iconView.frame != bounds {
            iconView.frame = bounds
        }
    }

    static func purgeSymbolCache() {
        symbolImageCache.removeAll()
    }

    private func updateShadowPathIfNeeded() {
        let size = bounds.size
        let radius = layer.cornerRadius
        guard size.width > 0, size.height > 0 else { return }
        guard size != lastShadowSize || radius != lastShadowRadius else { return }
        lastShadowSize = size
        lastShadowRadius = radius
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: radius
        ).cgPath
    }

    private static func cachedSymbol(named name: String, isReturn: Bool) -> UIImage? {
        let key = SymbolCacheKey(name: name, isReturn: isReturn)
        if let cached = symbolImageCache[key] {
            return cached
        }
        let config = isReturn ? returnSymbolConfig : controlSymbolConfig
        guard let image = UIImage(systemName: name, withConfiguration: config) else {
            return nil
        }
        symbolImageCache[key] = image
        return image
    }

    func bind(key: KeyboardKey) {
        if self.key != key {
            self.key = key
            lastAppliedKeyID = nil
            isPressedState = false
        }
    }

    func apply(context: KeyRenderContext) {
        guard let key else { return }
        if lastAppliedKeyID == key.id, lastAppliedContext == context {
            return
        }
        lastAppliedKeyID = key.id
        lastAppliedContext = context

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
            updateShadowPathIfNeeded()
        }

        layer.backgroundColor = (isPressedState ? colors.pressedBackground : colors.background).uiColor.cgColor
        layer.shadowColor = colors.shadow.uiColor.cgColor

        let contentAlpha: CGFloat = context.dimLabels ? 0.0 : 1.0
        let foreground = colors.foreground.uiColor

        if let symbolName = key.systemImageName(shift: context.shift, returnKey: context.returnKey) {
            if !titleLabel.isHidden { titleLabel.isHidden = true }
            if iconView.isHidden { iconView.isHidden = false }
            iconView.tintColor = foreground
            if iconView.alpha != contentAlpha { iconView.alpha = contentAlpha }

            let image = Self.cachedSymbol(named: symbolName, isReturn: key.action == .return)
            if iconView.image !== image {
                iconView.image = image
            }
        } else {
            if !iconView.isHidden { iconView.isHidden = true }
            if titleLabel.isHidden { titleLabel.isHidden = false }
            titleLabel.textColor = foreground
            if titleLabel.alpha != contentAlpha { titleLabel.alpha = contentAlpha }

            let targetFont = font(for: key, shift: context.shift)
            if titleLabel.font !== targetFont {
                titleLabel.font = targetFont
            }

            let title = key.displayTitle(shift: context.shift, returnKey: context.returnKey)
            if titleLabel.text != title {
                titleLabel.text = title
            }

            // Optical vertical centering matching Apple's iOS 26/27 keycaps without triggering layoutSubviews.
            let desiredOffset: CGFloat = switch key.action {
            case .character:
                context.shift.isShifted ? -1.0 : -2.0
            case .symbol:
                -1.0
            default:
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
            shift.isShifted ? Self.uppercaseLetterFont : Self.lowercaseLetterFont
        case .symbol:
            Self.symbolFont
        case .planeSwitch, .return:
            Self.actionFont
        case .space, .shift, .backspace, .globe:
            Self.regularControlFont
        }
    }
}
