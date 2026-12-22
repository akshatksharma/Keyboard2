import CoreGraphics
import Foundation

/// 2D velocity-accelerated spacebar trackpad cursor model inspired by Apple's iOS trackpad.
///
/// Lays out the surrounding document context into estimated wrapped rows so finger travel
/// moves smoothly horizontally with velocity gain (1x slow -> up to 4x fast) and vertically
/// across wrapped lines, translating back into exact character offsets for `UITextDocumentProxy`.
public enum TrackpadCursorEngine {
    public struct Sample: Equatable, Sendable {
        public let time: TimeInterval
        public let point: CGPoint

        public init(time: TimeInterval, point: CGPoint) {
            self.time = time
            self.point = point
        }
    }

    public struct Row: Equatable, Sendable {
        /// Character indices in the combined `before + after` text (excluding trailing newline).
        public let start: Int
        public let end: Int
        /// X offset before each character in `start...end`.
        public let xPositions: [CGFloat]

        public func nearestIndex(to x: CGFloat) -> Int {
            guard !xPositions.isEmpty else { return start }
            var lo = 0
            var hi = xPositions.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if xPositions[mid] < x {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            if lo > 0, (x - xPositions[lo - 1]) <= (xPositions[lo] - x) {
                lo -= 1
            }
            return start + lo
        }
    }

    public struct State: Equatable, Sendable {
        public private(set) var rows: [Row]
        public private(set) var cursorIndex: Int
        public private(set) var currentRow: Int
        public private(set) var virtualPoint: CGPoint
        public private(set) var lineHeight: CGFloat
        private var path: [Sample] = []

        public init(
            before: String,
            after: String,
            wrapWidth: CGFloat,
            lineHeight: CGFloat = 20.0,
            startPoint: CGPoint,
            startTime: TimeInterval
        ) {
            self.lineHeight = max(14.0, lineHeight)
            let combined = before + after
            let builtRows = TrackpadCursorEngine.layoutRows(text: combined, wrapWidth: max(120, wrapWidth))
            self.rows = builtRows
            self.cursorIndex = before.count

            let (rowIdx, xPos) = TrackpadCursorEngine.locate(index: before.count, in: builtRows)
            self.currentRow = rowIdx
            self.virtualPoint = CGPoint(x: xPos, y: (CGFloat(rowIdx) + 0.5) * self.lineHeight)
            self.path = [Sample(time: startTime, point: startPoint)]
        }

        /// Advances the virtual cursor point for a finger move and returns the character offset
        /// to pass to `adjustTextPosition(byCharacterOffset:)`.
        public mutating func move(to point: CGPoint, time: TimeInterval) -> Int {
            guard let previous = path.last else {
                path.append(Sample(time: time, point: point))
                return 0
            }

            let dx = point.x - previous.point.x
            let dy = point.y - previous.point.y
            path.append(Sample(time: time, point: point))
            if path.count > 12 {
                path.removeFirst(path.count - 12)
            }

            guard dx != 0 || dy != 0, !rows.isEmpty else { return 0 }

            let speed = TrackpadCursorEngine.speed(along: path)
            let gain = TrackpadCursorEngine.gain(speed: speed)

            let scaledDX = dx * gain
            let scaledDY = dy * gain

            // Clamp virtual Y to the document's wrapped row span.
            let maxY = CGFloat(rows.count) * lineHeight - 0.5
            let nextY = min(max(0.5, virtualPoint.y + scaledDY), max(0.5, maxY))
            let targetRow = min(max(0, Int(floor(nextY / lineHeight))), rows.count - 1)

            // Preserve virtual X across shorter lines when moving primarily vertically;
            // clamp X when moving horizontally on the current line.
            let rowWidth = rows[targetRow].xPositions.last ?? 0
            let nextX: CGFloat
            if targetRow != currentRow && abs(dy) > abs(dx) {
                nextX = virtualPoint.x + scaledDX
            } else {
                nextX = min(max(0, virtualPoint.x + scaledDX), rowWidth)
            }

            virtualPoint = CGPoint(x: nextX, y: nextY)
            currentRow = targetRow

            let clampedX = min(max(0, nextX), rowWidth)
            let targetIndex = rows[targetRow].nearestIndex(to: clampedX)
            let delta = targetIndex - cursorIndex
            if delta != 0 {
                cursorIndex = targetIndex
            }
            return delta
        }
    }

    public static let speedWindow: TimeInterval = 0.03
    public static let maxGain: CGFloat = 4.0

    /// Velocity-to-gain curve matching Apple's iOS trackpad (~1x slow, 1.4x at 400 pt/s, 2x at 1000, 2.6x at 2000).
    public static func gain(speed: CGFloat) -> CGFloat {
        if speed <= 1000 {
            return 1.0 + max(0, speed - 40) / 960.0
        }
        return min(maxGain, 2.0 + (speed - 1000) / 1690.0)
    }

    public static func speed(along path: [Sample]) -> CGFloat {
        guard let last = path.last, path.count > 1 else { return 0 }
        var first = path.count - 2
        while first > 0, (last.time - path[first - 1].time) <= speedWindow {
            first -= 1
        }
        var distance: CGFloat = 0
        for index in (first + 1)..<path.count {
            let dx = path[index].point.x - path[index - 1].point.x
            let dy = path[index].point.y - path[index - 1].point.y
            distance += hypot(dx, dy)
        }
        let dt = max(last.time - path[first].time, 1.0 / 120.0)
        return distance / dt
    }

    /// Estimates proportional body-font character advances so narrow characters (`i`, `l`)
    /// scrub faster than wide ones (`m`, `W`) without requiring UIKit font metrics in KeyboardCore.
    public static func estimatedAdvance(for character: Character) -> CGFloat {
        if character == " " { return 4.6 }
        if character == "\t" { return 24.0 }
        switch character {
        case "i", "l", "I", "j", "!", "|", ".", ",", ":", ";", "'", "`":
            return 4.8
        case "f", "r", "t", "(", ")", "[", "]", "-", "/":
            return 6.2
        case "m", "w", "M", "W", "@", "%":
            return 13.4
        default:
            if character.isUppercase {
                return 10.6
            }
            if character.unicodeScalars.first?.properties.isEmojiPresentation == true {
                return 18.0
            }
            return 8.8
        }
    }

    /// Wraps `text` into rows at `wrapWidth`, preferring word boundaries.
    public static func layoutRows(text: String, wrapWidth: CGFloat) -> [Row] {
        let chars = Array(text)
        guard !chars.isEmpty else {
            return [Row(start: 0, end: 0, xPositions: [0])]
        }

        var rows: [Row] = []
        var rowStart = 0
        var x: CGFloat = 0
        var positions: [CGFloat] = [0]
        var lastBreakIndex: Int?

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isNewline {
                rows.append(Row(start: rowStart, end: i, xPositions: positions))
                i += 1
                rowStart = i
                x = 0
                positions = [0]
                lastBreakIndex = nil
                continue
            }

            let advance = estimatedAdvance(for: ch)
            if x + advance > wrapWidth && i > rowStart {
                if let breakIdx = lastBreakIndex, breakIdx > rowStart {
                    // Wrap cleanly after the last whitespace.
                    let breakOffset = breakIdx - rowStart
                    let slicePositions = Array(positions.prefix(breakOffset + 1))
                    rows.append(Row(start: rowStart, end: breakIdx, xPositions: slicePositions))
                    i = breakIdx
                } else {
                    rows.append(Row(start: rowStart, end: i, xPositions: positions))
                }
                rowStart = i
                x = 0
                positions = [0]
                lastBreakIndex = nil
                continue
            }

            x += advance
            positions.append(x)
            if ch.isWhitespace {
                lastBreakIndex = i + 1
            }
            i += 1
        }

        rows.append(Row(start: rowStart, end: chars.count, xPositions: positions))
        return rows
    }

    private static func locate(index: Int, in rows: [Row]) -> (row: Int, x: CGFloat) {
        for (rowIdx, row) in rows.enumerated() {
            if index >= row.start && index <= row.end {
                let offset = min(max(0, index - row.start), row.xPositions.count - 1)
                return (rowIdx, row.xPositions[offset])
            }
        }
        guard let lastRow = rows.last else { return (0, 0) }
        return (rows.count - 1, lastRow.xPositions.last ?? 0)
    }
}
