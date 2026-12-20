import CoreGraphics
import Foundation

public struct KeyboardKeyLayoutAttributes: Equatable, Sendable {
    public let key: KeyboardKey
    public let visualFrame: CGRect
    public let hitFrame: CGRect

    public init(key: KeyboardKey, visualFrame: CGRect, hitFrame: CGRect) {
        self.key = key
        self.visualFrame = visualFrame
        self.hitFrame = hitFrame
    }
}

public enum KeyboardLayoutCalculator {
    /// Computes crisp visual frames and edge-to-edge hit frames (zero dead zones)
    /// purely from the grid's bounds size and layout metrics.
    public static func attributes(
        for rows: [[KeyboardKey]],
        in size: CGSize,
        metrics: KeyboardLayoutMetrics
    ) -> [KeyboardKeyLayoutAttributes] {
        guard size.width > 0, size.height > 0, !rows.isEmpty else {
            return []
        }

        let usableWidth = max(0, size.width - (metrics.horizontalInset * 2))
        // 10 standard keys + 9 inter-key gaps defines the canonical 1.0 unit width.
        let standardKeyUnitWidth = (usableWidth - (9 * metrics.keySpacing)) / 10.0

        var result: [KeyboardKeyLayoutAttributes] = []
        result.reserveCapacity(36)

        for (rowIndex, row) in rows.enumerated() {
            guard !row.isEmpty else { continue }

            let y = metrics.topInset + CGFloat(rowIndex) * (metrics.rowHeight + metrics.rowSpacing)
            let isFirstRow = rowIndex == 0
            let isLastRow = rowIndex == rows.count - 1

            let hitMinY = isFirstRow ? 0 : y - (metrics.rowSpacing / 2.0)
            let hitMaxY = isLastRow ? size.height : y + metrics.rowHeight + (metrics.rowSpacing / 2.0)
            let hitHeight = max(0, hitMaxY - hitMinY)

            let visualFrames = computeRowVisualFrames(
                row: row,
                rowIndex: rowIndex,
                y: y,
                rowHeight: metrics.rowHeight,
                totalWidth: size.width,
                usableWidth: usableWidth,
                standardKeyUnitWidth: standardKeyUnitWidth,
                metrics: metrics
            )

            // Expand hitFrames halfway into gaps and all the way to x = 0 / x = size.width at edges.
            for (index, key) in row.enumerated() {
                let visual = visualFrames[index]
                let hitMinX: CGFloat = if index == 0 {
                    0
                } else {
                    (visualFrames[index - 1].maxX + visual.minX) / 2.0
                }
                let hitMaxX: CGFloat = if index == row.count - 1 {
                    size.width
                } else {
                    (visual.maxX + visualFrames[index + 1].minX) / 2.0
                }

                let hit = CGRect(
                    x: hitMinX,
                    y: hitMinY,
                    width: max(0, hitMaxX - hitMinX),
                    height: hitHeight
                )
                result.append(KeyboardKeyLayoutAttributes(key: key, visualFrame: visual, hitFrame: hit))
            }
        }

        return result
    }

    private static func computeRowVisualFrames(
        row: [KeyboardKey],
        rowIndex: Int,
        y: CGFloat,
        rowHeight: CGFloat,
        totalWidth: CGFloat,
        usableWidth: CGFloat,
        standardKeyUnitWidth: CGFloat,
        metrics: KeyboardLayoutMetrics
    ) -> [CGRect] {
        let gapTotal = CGFloat(max(0, row.count - 1)) * metrics.keySpacing
        let hasFlexibleKey = row.contains { $0.width == .flexible }

        if hasFlexibleKey {
            // Fixed-width keys consume their proportional widths; flexible key(s) split remaining space.
            var fixedTotal: CGFloat = 0
            var flexibleCount = 0
            for key in row {
                switch key.width {
                case let .standard(weight):
                    fixedTotal += weight * standardKeyUnitWidth
                case .flexible:
                    flexibleCount += 1
                }
            }

            let remaining = max(0, usableWidth - gapTotal - fixedTotal)
            let flexWidth = flexibleCount > 0 ? remaining / CGFloat(flexibleCount) : 0

            var x = metrics.horizontalInset
            return row.map { key in
                let width: CGFloat = switch key.width {
                case let .standard(weight): weight * standardKeyUnitWidth
                case .flexible: flexWidth
                }
                let rect = CGRect(x: x, y: y, width: width, height: rowHeight)
                x += width + metrics.keySpacing
                return rect
            }
        }

        // Row 2 on alphabetic QWERTY has 9 equal standard keys centered with ~0.5 key inset on each side.
        let isCenteredNineKeyRow = rowIndex == 1 && row.count == 9 && row.allSatisfy { $0.width == .standard(1.0) }
        if isCenteredNineKeyRow {
            let rowContentWidth = (9 * standardKeyUnitWidth) + (8 * metrics.keySpacing)
            var x = (totalWidth - rowContentWidth) / 2.0
            return row.map { _ in
                let rect = CGRect(x: x, y: y, width: standardKeyUnitWidth, height: rowHeight)
                x += standardKeyUnitWidth + metrics.keySpacing
                return rect
            }
        }

        // Row 3 on QWERTY (Shift + 7 letters + Backspace) keeps letters standard width
        // and pushes Shift/Backspace cleanly to the outer edges with a subtle iOS-like inner gap.
        let isShiftedThirdRow = rowIndex == 2 && row.count == 9 && row.first?.action == .shift && row.last?.action == .backspace
        if isShiftedThirdRow {
            let letterCount: CGFloat = 7
            let lettersBlockWidth = (letterCount * standardKeyUnitWidth) + ((letterCount - 1) * metrics.keySpacing)
            let lettersStartX = (totalWidth - lettersBlockWidth) / 2.0
            let innerGap = metrics.keySpacing * 2.0
            let sideKeyWidth = max(standardKeyUnitWidth, lettersStartX - metrics.horizontalInset - innerGap)

            var frames: [CGRect] = []
            frames.reserveCapacity(9)

            // Shift
            frames.append(CGRect(x: metrics.horizontalInset, y: y, width: sideKeyWidth, height: rowHeight))

            // Z..M
            var x = lettersStartX
            for _ in 0..<7 {
                frames.append(CGRect(x: x, y: y, width: standardKeyUnitWidth, height: rowHeight))
                x += standardKeyUnitWidth + metrics.keySpacing
            }

            // Backspace
            let backspaceX = totalWidth - metrics.horizontalInset - sideKeyWidth
            frames.append(CGRect(x: backspaceX, y: y, width: sideKeyWidth, height: rowHeight))
            return frames
        }

        // General proportional row (10-key rows, numeric/symbolic row 3, etc.)
        let totalWeight = row.reduce(CGFloat(0)) { partial, key in
            switch key.width {
            case let .standard(weight): partial + weight
            case .flexible: partial + 1.0
            }
        }
        let unitWidth = totalWeight > 0 ? (usableWidth - gapTotal) / totalWeight : 0

        var x = metrics.horizontalInset
        return row.map { key in
            let weight: CGFloat = switch key.width {
            case let .standard(w): w
            case .flexible: 1.0
            }
            let width = weight * unitWidth
            let rect = CGRect(x: x, y: y, width: width, height: rowHeight)
            x += width + metrics.keySpacing
            return rect
        }
    }
}
