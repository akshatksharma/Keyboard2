import CoreGraphics
import Foundation

/// iPhone screen size classes matching Apple's distinct portrait keyboard geometries.
public enum KeyboardPhoneSize: Equatable, Sendable {
    /// Home-button iPhones (SE, 667 pt tall).
    case homeButton
    /// Regular Face ID iPhones (844–874 pt: 16, 17, 17 Pro).
    case regular
    /// Large iPhones (900+ pt: Air, Plus, Pro Max).
    case large

    public static func current(screenSize: CGSize) -> KeyboardPhoneSize {
        let tall = max(screenSize.width, screenSize.height)
        if tall < 700 { return .homeButton }
        return tall < 900 ? .regular : .large
    }
}

public struct KeyboardLayoutMetrics: Equatable, Sendable {
    public var accessoryBarHeight: CGFloat
    public var rowHeight: CGFloat
    public var rowSpacing: CGFloat
    public var keySpacing: CGFloat
    public var horizontalInset: CGFloat
    public var topInset: CGFloat
    public var bottomInset: CGFloat
    public var middleRowSideInsetRatio: CGFloat
    /// True when landscape row-3 modifiers use a fixed letter ratio (1.33x) rather than Apple's portrait formula.
    public var isLandscape: Bool

    public init(
        accessoryBarHeight: CGFloat,
        rowHeight: CGFloat,
        rowSpacing: CGFloat,
        keySpacing: CGFloat,
        horizontalInset: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        middleRowSideInsetRatio: CGFloat = 0.5,
        isLandscape: Bool = false
    ) {
        self.accessoryBarHeight = accessoryBarHeight
        self.rowHeight = rowHeight
        self.rowSpacing = rowSpacing
        self.keySpacing = keySpacing
        self.horizontalInset = horizontalInset
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.middleRowSideInsetRatio = middleRowSideInsetRatio
        self.isLandscape = isLandscape
    }

    public var gridHeight: CGFloat {
        topInset + (4 * rowHeight) + (3 * rowSpacing) + bottomInset
    }

    public var totalHeight: CGFloat {
        accessoryBarHeight + gridHeight
    }

    /// Apple's measured prediction bar height on iOS 26/27 (44 pt), giving up 6 pt first when constrained.
    public static let standardBarHeight: CGFloat = 44
    public static let minimumBarHeight: CGFloat = 38

    /// Apple iOS 26 regular iPhone portrait metrics (44 pt bar + 8 pt gap + 4x43 pt rows + 3x11 pt gaps + 3 pt bottom = 260 pt).
    public static let portraitRegularIOS26 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 43,
        rowSpacing: 11,
        keySpacing: 6,
        horizontalInset: 6.5,
        topInset: 8,
        bottomInset: 3
    )

    /// Apple iOS 27 regular iPhone portrait metrics (44 pt bar + 8 pt gap + 4x42 pt rows + 3x11 pt gaps + 0 pt bottom = 253 pt).
    public static let portraitRegularIOS27 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 42,
        rowSpacing: 11,
        keySpacing: 6,
        horizontalInset: 6.5,
        topInset: 8,
        bottomInset: 0
    )

    /// Apple Home-button (SE) portrait metrics (260 pt).
    public static let portraitHomeButton = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 42,
        rowSpacing: 12,
        keySpacing: 6,
        horizontalInset: 6.5,
        topInset: 8,
        bottomInset: 4
    )

    /// Apple large iPhone (Air / Pro Max) portrait metrics on iOS 26 (270 pt).
    public static let portraitLargeIOS26 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 45,
        rowSpacing: 11,
        keySpacing: 6,
        horizontalInset: 6.5,
        topInset: 8,
        bottomInset: 5
    )

    /// Apple large iPhone (Air / Pro Max) portrait metrics on iOS 27 (272 pt).
    public static let portraitLargeIOS27 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 45,
        rowSpacing: 11,
        keySpacing: 6,
        horizontalInset: 6.5,
        topInset: 8,
        bottomInset: 7
    )

    /// Apple landscape metrics on iOS 26 (44 pt bar + 6 pt gap + 4x27.33 pt rows + 3x8 pt gaps + 4 pt bottom = 187.33 pt).
    public static let landscapeIOS26 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 82.0 / 3.0,
        rowSpacing: 8,
        keySpacing: 6,
        horizontalInset: 24,
        topInset: 6,
        bottomInset: 4,
        isLandscape: true
    )

    /// Apple landscape metrics on iOS 27 (44 pt bar + 6 pt gap + 4x32 pt rows + 3x8 pt gaps + 2 pt bottom = 204 pt).
    public static let landscapeIOS27 = KeyboardLayoutMetrics(
        accessoryBarHeight: standardBarHeight,
        rowHeight: 32,
        rowSpacing: 8,
        keySpacing: 6,
        horizontalInset: 24,
        topInset: 6,
        bottomInset: 2,
        isLandscape: true
    )

    public static let portraitPhone: KeyboardLayoutMetrics = portraitRegularIOS26
    public static let landscapePhone: KeyboardLayoutMetrics = landscapeIOS26

    public static func metrics(
        forWidth width: CGFloat,
        isCompactHeight: Bool,
        screenSize: CGSize? = nil,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> KeyboardLayoutMetrics {
        let isIOS26 = osMajorVersion == 26
        if isCompactHeight || width > 560 {
            return isIOS26 ? .landscapeIOS26 : .landscapeIOS27
        }

        let phoneSize: KeyboardPhoneSize
        if let screenSize, screenSize.width > 0, screenSize.height > 0 {
            phoneSize = KeyboardPhoneSize.current(screenSize: screenSize)
        } else if width >= 414 {
            phoneSize = .large
        } else if width <= 375 {
            phoneSize = .regular
        } else {
            phoneSize = .regular
        }

        var base: KeyboardLayoutMetrics = switch phoneSize {
        case .homeButton:
            .portraitHomeButton
        case .regular:
            isIOS26 ? .portraitRegularIOS26 : .portraitRegularIOS27
        case .large:
            isIOS26 ? .portraitLargeIOS26 : .portraitLargeIOS27
        }

        if width > 0, width < 370 {
            base.horizontalInset = 3.0
        }
        return base
    }

    /// Gracefully fits metrics into a host-constrained height (e.g. Spotlight) without clipping Row 4.
    /// First trims up to 6 pt from the 44 pt accessory bar down to 38 pt, then scales row height and gaps evenly.
    public func fitted(toHeight availableHeight: CGFloat) -> KeyboardLayoutMetrics {
        guard availableHeight > 0, availableHeight < totalHeight - 0.5 else {
            return self
        }

        var adjusted = self
        if adjusted.accessoryBarHeight > Self.minimumBarHeight {
            let barSurplus = adjusted.accessoryBarHeight - Self.minimumBarHeight
            let give = min(barSurplus, adjusted.totalHeight - availableHeight)
            adjusted.accessoryBarHeight -= give
        }

        let remainingForGrid = availableHeight - adjusted.accessoryBarHeight
        guard availableHeight < adjusted.totalHeight - 0.5, remainingForGrid >= adjusted.gridHeight * 0.5 else {
            return adjusted
        }

        let verticalRowsContent = (4 * adjusted.rowHeight) + (3 * adjusted.rowSpacing)
        let targetRowsContent = max(1, remainingForGrid - adjusted.topInset - adjusted.bottomInset)
        let scale = targetRowsContent / verticalRowsContent
        adjusted.rowHeight *= scale
        adjusted.rowSpacing *= scale
        return adjusted
    }
}
