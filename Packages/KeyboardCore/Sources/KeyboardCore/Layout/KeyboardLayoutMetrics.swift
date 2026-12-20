import CoreGraphics
import Foundation

public struct KeyboardLayoutMetrics: Equatable, Sendable {
    public var accessoryBarHeight: CGFloat
    public var rowHeight: CGFloat
    public var rowSpacing: CGFloat
    public var keySpacing: CGFloat
    public var horizontalInset: CGFloat
    public var topInset: CGFloat
    public var bottomInset: CGFloat
    public var middleRowSideInsetRatio: CGFloat

    public init(
        accessoryBarHeight: CGFloat,
        rowHeight: CGFloat,
        rowSpacing: CGFloat,
        keySpacing: CGFloat,
        horizontalInset: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        middleRowSideInsetRatio: CGFloat = 0.5
    ) {
        self.accessoryBarHeight = accessoryBarHeight
        self.rowHeight = rowHeight
        self.rowSpacing = rowSpacing
        self.keySpacing = keySpacing
        self.horizontalInset = horizontalInset
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.middleRowSideInsetRatio = middleRowSideInsetRatio
    }

    public var gridHeight: CGFloat {
        topInset + (4 * rowHeight) + (3 * rowSpacing) + bottomInset
    }

    public var totalHeight: CGFloat {
        accessoryBarHeight + gridHeight
    }

    public static let portraitPhone = KeyboardLayoutMetrics(
        accessoryBarHeight: 40,
        rowHeight: 45,
        rowSpacing: 10,
        keySpacing: 6,
        horizontalInset: 6,
        topInset: 6,
        bottomInset: 6
    )

    public static let landscapePhone = KeyboardLayoutMetrics(
        accessoryBarHeight: 38,
        rowHeight: 34,
        rowSpacing: 8,
        keySpacing: 5,
        horizontalInset: 24,
        topInset: 4,
        bottomInset: 4
    )

    public static func metrics(forWidth width: CGFloat, isCompactHeight: Bool) -> KeyboardLayoutMetrics {
        if isCompactHeight || width > 560 {
            return .landscapePhone
        }
        return .portraitPhone
    }
}
