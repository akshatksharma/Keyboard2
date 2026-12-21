import KeyboardCore
import QuartzCore
import SwiftUI
import UIKit

/// Bare-metal single-view QWERTY surface for isolating touch drops:
/// - Identical KeyboardLayoutCalculator geometry as KeyboardGridView
/// - ZERO subviews, ZERO UIGestureRecognizer, ZERO callouts, ZERO haptics,
///   ZERO input clicks, ZERO UIGlassEffect, ZERO UITextChecker, ZERO @Observable
/// - Compares raw UIWindow.sendEvent(.began) touches against UIView.touchesBegan
public final class RawTouchKeyboardView: UIView {
    public struct Stats: Equatable, Sendable {
        public var windowBegan: Int = 0
        public var windowNilView: Int = 0
        public var viewBegan: Int = 0
        public var viewCancelled: Int = 0
        public var winOnlyDrops: Int = 0
        public var committedText: String = ""

        public init() {}
    }

    private struct TouchLogRow {
        let elapsedMs: Double
        let kind: String
        let point: CGPoint
        let key: String
        let detail: String
    }

    private struct ActiveRawTouch {
        let startTimestamp: TimeInterval
        let keyID: KeyID
    }

    public var onStatsChanged: ((Stats) -> Void)?

    private var attributes: [KeyboardKeyLayoutAttributes] = []
    private var pressedKeyIDs: Set<KeyID> = []
    private var activeTouches: [ObjectIdentifier: ActiveRawTouch] = [:]
    private var pendingWindowTouches: [ObjectIdentifier: TouchWindowMonitor.RawTouchEvent] = [:]

    private var stats = Stats()
    private var rows: [TouchLogRow] = []
    private var originTimestamp: TimeInterval?
    private var lagSamplesMs: [Double] = []
    private var dwellSamplesMs: [Double] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.secondarySystemBackground
        isMultipleTouchEnabled = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            TouchWindowMonitor.shared.attach(targetView: self) { [weak self] raw in
                self?.handleWindowRawBegan(raw)
            }
        } else {
            TouchWindowMonitor.shared.detach(targetView: self)
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let layout = KeyboardLayoutProvider.layout(for: .alphabetic, keyboardType: .default, needsGlobeKey: false)
        attributes = KeyboardLayoutCalculator.attributes(for: layout, in: bounds.size, metrics: .portraitPhone)
        setNeedsDisplay()
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let font = UIFont.systemFont(ofSize: 21, weight: .regular)
        let smallFont = UIFont.systemFont(ofSize: 15, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        for attr in attributes {
            let isPressed = pressedKeyIDs.contains(attr.key.id)
            let fillColor: UIColor = if isPressed {
                .systemBlue.withAlphaComponent(0.35)
            } else if attr.key.role == .character {
                .systemBackground
            } else {
                .systemGray4
            }

            let path = UIBezierPath(roundedRect: attr.visualFrame, cornerRadius: 8)
            ctx.saveGState()
            fillColor.setFill()
            path.fill()
            ctx.restoreGState()

            let title = attr.key.displayTitle(shift: .lowercase, returnKey: .return)
                ?? (attr.key.action == .backspace ? "⌫" : (attr.key.action == .shift ? "⇧" : ""))
            let useFont = title.count > 1 ? smallFont : font
            let attrs: [NSAttributedString.Key: Any] = [
                .font: useFont,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ]
            let textSize = (title as NSString).size(withAttributes: attrs)
            let drawRect = CGRect(
                x: attr.visualFrame.minX,
                y: attr.visualFrame.midY - (textSize.height / 2.0),
                width: attr.visualFrame.width,
                height: textSize.height
            )
            (title as NSString).draw(in: drawRect, withAttributes: attrs)
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let nowWall = CACurrentMediaTime()
        let sorted = touches.sorted { $0.timestamp < $1.timestamp }

        for touch in sorted {
            let id = ObjectIdentifier(touch)
            pendingWindowTouches.removeValue(forKey: id)
            let point = touch.location(in: self)
            let lagMs = max(0, (nowWall - touch.timestamp) * 1000.0)
            lagSamplesMs.append(lagMs)
            stats.viewBegan += 1

            guard let hit = attributes.first(where: { $0.hitFrame.contains(point) }) else {
                appendRow(kind: "MISS", timestamp: touch.timestamp, point: point, key: "-", detail: String(format: "r=%.1f lag=%.1fms", touch.majorRadius, lagMs))
                continue
            }

            activeTouches[id] = ActiveRawTouch(startTimestamp: touch.timestamp, keyID: hit.key.id)
            pressedKeyIDs.insert(hit.key.id)

            switch hit.key.action {
            case let .character(lower, _):
                stats.committedText.append(lower)
            case let .symbol(sym):
                stats.committedText.append(sym)
            case .space:
                stats.committedText.append(" ")
            case .backspace:
                if !stats.committedText.isEmpty {
                    stats.committedText.removeLast()
                }
            case .return:
                stats.committedText.append("\n")
            case .shift, .planeSwitch, .globe:
                break
            }

            appendRow(
                kind: "DOWN",
                timestamp: touch.timestamp,
                point: point,
                key: hit.key.id.rawValue,
                detail: String(format: "r=%.1f lag=%.1fms", touch.majorRadius, lagMs)
            )
        }

        flushStaleWindowTouches(nowWall: nowWall)
        setNeedsDisplay()
        onStatsChanged?(stats)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if let active = activeTouches.removeValue(forKey: id) {
                pressedKeyIDs.remove(active.keyID)
                dwellSamplesMs.append(max(0, (touch.timestamp - active.startTimestamp) * 1000.0))
            }
        }
        setNeedsDisplay()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        stats.viewCancelled += touches.count
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            if let active = activeTouches.removeValue(forKey: id) {
                pressedKeyIDs.remove(active.keyID)
                appendRow(kind: "CANCEL", timestamp: touch.timestamp, point: point, key: active.keyID.rawValue, detail: "cancelled")
            }
        }
        setNeedsDisplay()
        onStatsChanged?(stats)
    }

    public func resetSession() {
        stats = Stats()
        rows.removeAll(keepingCapacity: true)
        activeTouches.removeAll(keepingCapacity: true)
        pendingWindowTouches.removeAll(keepingCapacity: true)
        pressedKeyIDs.removeAll(keepingCapacity: true)
        originTimestamp = nil
        lagSamplesMs.removeAll(keepingCapacity: true)
        dwellSamplesMs.removeAll(keepingCapacity: true)
        setNeedsDisplay()
        onStatsChanged?(stats)
    }

    public func formattedReport() -> String {
        flushStaleWindowTouches(nowWall: CACurrentMediaTime(), forceAll: true)
        let sortedLag = lagSamplesMs.sorted()
        let sortedDwell = dwellSamplesMs.sorted()

        var lines: [String] = []
        lines.append(String(format: "# Keyboard2 Bare-Metal Raw Touch Report (bounds=%.0fx%.0f)", bounds.width, bounds.height))
        lines.append("# summary: winBegan=\(stats.windowBegan) winNilView=\(stats.windowNilView) viewBegan=\(stats.viewBegan) winOnlyDrops=\(stats.winOnlyDrops) cancels=\(stats.viewCancelled)")
        if !sortedLag.isEmpty || !sortedDwell.isEmpty {
            lines.append(
                String(
                    format: "# touch_stats: lag_p50=%.1fms lag_p95=%.1fms lag_max=%.1fms dwell_min=%.1fms dwell_p50=%.1fms dwell_max=%.1fms",
                    percentile(sortedLag, 0.50),
                    percentile(sortedLag, 0.95),
                    sortedLag.last ?? 0,
                    sortedDwell.first ?? 0,
                    percentile(sortedDwell, 0.50),
                    sortedDwell.last ?? 0
                )
            )
        }
        lines.append("# text: \"\(stats.committedText.replacingOccurrences(of: "\n", with: "\\n"))\"")
        lines.append("# t_ms     | event      | pos(x,y)       | key              | detail")
        for row in rows {
            let t = String(format: "%8.1f", row.elapsedMs)
            let kind = row.kind.padding(toLength: 10, withPad: " ", startingAt: 0)
            let pos = String(format: "(%5.1f,%5.1f)", row.point.x, row.point.y)
            let key = row.key.padding(toLength: 16, withPad: " ", startingAt: 0)
            lines.append("\(t) | \(kind) | \(pos) | \(key) | \(row.detail)")
        }
        return lines.joined(separator: "\n")
    }

    private func handleWindowRawBegan(_ raw: TouchWindowMonitor.RawTouchEvent) {
        stats.windowBegan += 1
        if !raw.hasView {
            stats.windowNilView += 1
        }
        if activeTouches[raw.touchID] == nil {
            pendingWindowTouches[raw.touchID] = raw
        }
        flushStaleWindowTouches(nowWall: raw.wallTime)
        onStatsChanged?(stats)
    }

    private func flushStaleWindowTouches(nowWall: TimeInterval, forceAll: Bool = false) {
        guard !pendingWindowTouches.isEmpty else { return }
        var expiredIDs: [ObjectIdentifier] = []
        for (id, raw) in pendingWindowTouches {
            if forceAll || (nowWall - raw.wallTime) >= 0.08 {
                expiredIDs.append(id)
                stats.winOnlyDrops += 1
                appendRow(
                    kind: "WIN_ONLY",
                    timestamp: raw.timestamp,
                    point: raw.pointInTarget,
                    key: "-",
                    detail: String(
                        format: "view=%@ r=%.1f coal=%d",
                        raw.viewDescription,
                        raw.majorRadius,
                        raw.coalescedCount
                    )
                )
            }
        }
        for id in expiredIDs {
            pendingWindowTouches.removeValue(forKey: id)
        }
    }

    private func appendRow(kind: String, timestamp: TimeInterval, point: CGPoint, key: String, detail: String) {
        let origin: TimeInterval
        if let existing = originTimestamp {
            origin = existing
        } else {
            originTimestamp = timestamp
            origin = timestamp
        }
        let elapsed = max(0, (timestamp - origin) * 1000.0)
        rows.append(TouchLogRow(elapsedMs: elapsed, kind: kind, point: point, key: key, detail: detail))
        if rows.count > 400 {
            rows.removeFirst(rows.count - 400)
        }
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }
}

/// SwiftUI bridge for RawTouchKeyboardView used in the Touch Lab tab.
public struct RawTouchKeyboardRepresentable: UIViewRepresentable {
    public let onViewReady: (RawTouchKeyboardView) -> Void
    public let onStatsChanged: (RawTouchKeyboardView.Stats) -> Void

    public init(
        onViewReady: @escaping (RawTouchKeyboardView) -> Void,
        onStatsChanged: @escaping (RawTouchKeyboardView.Stats) -> Void
    ) {
        self.onViewReady = onViewReady
        self.onStatsChanged = onStatsChanged
    }

    public func makeUIView(context: Context) -> RawTouchKeyboardView {
        let view = RawTouchKeyboardView()
        view.onStatsChanged = onStatsChanged
        onViewReady(view)
        return view
    }

    public func updateUIView(_ uiView: RawTouchKeyboardView, context: Context) {
        uiView.onStatsChanged = onStatsChanged
    }
}
