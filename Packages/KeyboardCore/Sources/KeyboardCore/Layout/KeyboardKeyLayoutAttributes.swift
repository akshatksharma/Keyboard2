import CoreGraphics
import Foundation

public struct KeyboardKeyLayoutAttributes: Equatable, Sendable {
    public let key: KeyboardKey
    public let row: Int
    public let visualFrame: CGRect
    public let hitFrame: CGRect
    /// Additional upper-gap band owned by the Spacebar directly underneath Row 3 letter keys.
    public let gapHitFrame: CGRect?

    public init(
        key: KeyboardKey,
        row: Int = 0,
        visualFrame: CGRect,
        hitFrame: CGRect,
        gapHitFrame: CGRect? = nil
    ) {
        self.key = key
        self.row = row
        self.visualFrame = visualFrame
        self.hitFrame = hitFrame
        self.gapHitFrame = gapHitFrame
    }

    /// True if `point` falls within either the primary hit frame or an auxiliary gap band.
    public func contains(_ point: CGPoint) -> Bool {
        hitFrame.contains(point) || (gapHitFrame?.contains(point) == true)
    }
}

public enum KeyboardLayoutCalculator {
    /// Apple's portrait Shift/Delete width formula from letter pitch (`1.227 * pitch - 3`),
    /// or `1.33 * letterWidth` in landscape.
    public static func modifierWidth(
        letterWidth: CGFloat,
        spacing: CGFloat,
        isLandscape: Bool
    ) -> CGFloat {
        if isLandscape {
            return 1.33 * letterWidth
        }
        return max(letterWidth, (1.227 * (letterWidth + spacing)) - 3.0)
    }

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

        // Pass 1: compute visual frames for all rows so Row 3 can query the Spacebar's horizontal span.
        var allRowVisualFrames: [[CGRect]] = []
        allRowVisualFrames.reserveCapacity(rows.count)

        for (rowIndex, row) in rows.enumerated() {
            let y = metrics.topInset + CGFloat(rowIndex) * (metrics.rowHeight + metrics.rowSpacing)
            let frames = computeRowVisualFrames(
                row: row,
                rowIndex: rowIndex,
                y: y,
                rowHeight: metrics.rowHeight,
                totalWidth: size.width,
                usableWidth: usableWidth,
                standardKeyUnitWidth: standardKeyUnitWidth,
                metrics: metrics
            )
            allRowVisualFrames.append(frames)
        }

        // Locate the bottom-row Spacebar visual frame (if present) so Spacebar can claim the full
        // row gap above it (matching Apple's keyboard), while keys over 123/Return keep a 50/50 split.
        let spaceVisualFrame: CGRect? = {
            guard rows.count >= 4 else { return nil }
            let bottomRow = rows[3]
            guard let spaceIndex = bottomRow.firstIndex(where: { $0.action == .space }),
                  allRowVisualFrames[3].indices.contains(spaceIndex) else {
                return nil
            }
            return allRowVisualFrames[3][spaceIndex]
        }()

        var spaceUpperGapSpan: (minX: CGFloat, maxX: CGFloat)?
        var result: [KeyboardKeyLayoutAttributes] = []
        result.reserveCapacity(36)

        // Pass 2: build hit frames and Spacebar upper-gap band.
        for (rowIndex, row) in rows.enumerated() {
            guard !row.isEmpty else { continue }

            let y = metrics.topInset + CGFloat(rowIndex) * (metrics.rowHeight + metrics.rowSpacing)
            let isFirstRow = rowIndex == 0
            let isLastRow = rowIndex == rows.count - 1

            let hitMinY = isFirstRow ? 0 : y - (metrics.rowSpacing / 2.0)
            let hitMaxY = isLastRow ? size.height : y + metrics.rowHeight + (metrics.rowSpacing / 2.0)
            let visualFrames = allRowVisualFrames[rowIndex]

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

                var effectiveMaxY = hitMaxY
                // Row 3 keys whose centers sit over the Spacebar end at their visual bottom edge;
                // the Spacebar claims that entire inter-row gap via `gapHitFrame`.
                if rowIndex == 2,
                   let spaceFrame = spaceVisualFrame,
                   visual.midX > spaceFrame.minX,
                   visual.midX < spaceFrame.maxX {
                    effectiveMaxY = visual.maxY
                    if let existing = spaceUpperGapSpan {
                        spaceUpperGapSpan = (min(existing.minX, hitMinX), max(existing.maxX, hitMaxX))
                    } else {
                        spaceUpperGapSpan = (hitMinX, hitMaxX)
                    }
                }

                let hit = CGRect(
                    x: hitMinX,
                    y: hitMinY,
                    width: max(0, hitMaxX - hitMinX),
                    height: max(0, effectiveMaxY - hitMinY)
                )

                var gapHit: CGRect?
                if rowIndex == 3, key.action == .space, let span = spaceUpperGapSpan {
                    let gapTop = y - metrics.rowSpacing
                    gapHit = CGRect(
                        x: span.minX,
                        y: gapTop,
                        width: max(0, span.maxX - span.minX),
                        height: max(0, metrics.rowSpacing / 2.0)
                    )
                }

                result.append(
                    KeyboardKeyLayoutAttributes(
                        key: key,
                        row: rowIndex,
                        visualFrame: visual,
                        hitFrame: hit,
                        gapHitFrame: gapHit
                    )
                )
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
        guard !row.isEmpty else { return [] }
        let gapTotal = CGFloat(max(0, row.count - 1)) * metrics.keySpacing
        let hasFlexibleKey = row.contains { $0.width == .flexible }

        // Apple portrait bottom row column alignment:
        // For standard text bottom rows (`123`, optional `globe`, `space`, `return`),
        // snap leading control block to Z's right edge (2.5 pitches), Space to X..N, and Return to M..edge (7.5 pitches).
        if rowIndex == 3,
           !metrics.isLandscape,
           hasFlexibleKey,
           let spaceIdx = row.firstIndex(where: { $0.action == .space }),
           row.last?.action == .return,
           spaceIdx == row.count - 2 {
            let pitch = standardKeyUnitWidth + metrics.keySpacing
            let left = metrics.horizontalInset
            let right = totalWidth - metrics.horizontalInset
            let leadBlockEnd = left + (2.5 * pitch) - metrics.keySpacing
            let returnStart = left + (7.5 * pitch)

            var frames: [CGRect] = []
            frames.reserveCapacity(row.count)

            let leadCount = spaceIdx
            if leadCount > 0 {
                let leadWidth = (leadBlockEnd - left - (CGFloat(leadCount - 1) * metrics.keySpacing)) / CGFloat(leadCount)
                var x = left
                for _ in 0..<leadCount {
                    frames.append(CGRect(x: x, y: y, width: max(0, leadWidth), height: rowHeight))
                    x += leadWidth + metrics.keySpacing
                }
            }

            let spaceStart = leadCount > 0 ? leadBlockEnd + metrics.keySpacing : left
            let spaceEnd = returnStart - metrics.keySpacing
            frames.append(CGRect(x: spaceStart, y: y, width: max(standardKeyUnitWidth, spaceEnd - spaceStart), height: rowHeight))
            frames.append(CGRect(x: returnStart, y: y, width: max(standardKeyUnitWidth, right - returnStart), height: rowHeight))
            return frames
        }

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
        // and uses Apple's measured Shift/Backspace width (`1.227 * pitch - 3` portrait, `1.33 * lw` landscape).
        let isShiftedThirdRow = rowIndex == 2 && row.count == 9 && row.first?.action == .shift && row.last?.action == .backspace
        if isShiftedThirdRow {
            let letterCount: CGFloat = 7
            let lettersBlockWidth = (letterCount * standardKeyUnitWidth) + ((letterCount - 1) * metrics.keySpacing)
            let lettersStartX = (totalWidth - lettersBlockWidth) / 2.0
            let maxAllowedSideWidth = max(standardKeyUnitWidth, lettersStartX - metrics.horizontalInset - metrics.keySpacing)
            let appleSideWidth = modifierWidth(
                letterWidth: standardKeyUnitWidth,
                spacing: metrics.keySpacing,
                isLandscape: metrics.isLandscape
            )
            let sideKeyWidth = min(appleSideWidth, maxAllowedSideWidth)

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
