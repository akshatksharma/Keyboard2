import CoreGraphics
import Foundation

/// Lightweight ring-buffer recorder for diagnosing multi-touch typing behavior
/// across the full stack (window touch probe, hitTest, grid touches,
/// CADisplayLink frame hitches, UI layout/updateProperties/callout, UITextChecker,
/// and host proxy output verification).
@MainActor
public final class TouchTraceRecorder {
    public enum EventKind: String, Sendable {
        case down = "DOWN"
        case downMiss = "DOWN_MISS"
        case rollover = "ROLLOVER"
        case slide = "SLIDE"
        case up = "UP"
        case cancel = "CANCEL"
        case mode = "MODE"
        case planeSwitch = "PLANE"
        case probeOnly = "PROBE_ONLY"
        case hitOther = "HIT_OTHER"
        case unmatchedHit = "UNMATCH_HIT"
        case stall = "STALL"
        case hitch = "HITCH"
        case orphanUp = "ORPHAN_UP"
        case ghostTouch = "GHOST"
    }

    public enum LatencyCategory: String, Sendable {
        case feedback = "feedback"
        case commit = "commit"
        case syncHost = "syncHost"
        case textChecker = "textChecker"
        case gridLayout = "gridLayout"
        case gridProps = "gridProps"
        case barProps = "barProps"
        case callout = "callout"
    }

    public enum HostCallbackKind: String, Sendable {
        case textDidChange
        case selectionDidChange
    }

    public struct Entry: Equatable, Sendable {
        public let elapsedMs: Double
        public let kind: EventKind
        public let touchNumber: Int
        public let point: CGPoint
        public let keyID: String
        public let detail: String

        public init(
            elapsedMs: Double,
            kind: EventKind,
            touchNumber: Int,
            point: CGPoint,
            keyID: String,
            detail: String
        ) {
            self.elapsedMs = elapsedMs
            self.kind = kind
            self.touchNumber = touchNumber
            self.point = point
            self.keyID = keyID
            self.detail = detail
        }
    }

    public struct Summary: Equatable, Sendable {
        public var totalDowns: Int = 0
        public var commits: Int = 0
        public var rollovers: Int = 0
        public var slides: Int = 0
        public var misses: Int = 0
        public var cancels: Int = 0
        public var probeOnly: Int = 0
        public var hitOther: Int = 0
        public var hitTestTouches: Int = 0
        public var unmatchedHits: Int = 0
        public var windowBegan: Int = 0
        public var windowNilView: Int = 0
        public var stalls: Int = 0
        public var hitches: Int = 0
        public var orphanUps: Int = 0
        public var ghostTouches: Int = 0

        public var maxLagMs: Double = 0
        public var maxGateDelayMs: Double = 0
        public var maxFeedbackMs: Double = 0
        public var maxCommitMs: Double = 0
        public var maxSyncHostMs: Double = 0
        public var maxTextCheckerMs: Double = 0

        public var maxFrameMs: Double = 0
        public var totalHitchMs: Double = 0
        public var refreshHz: Int = 0

        public var gridLayoutCount: Int = 0
        public var maxGridLayoutMs: Double = 0
        public var gridPropsCount: Int = 0
        public var maxGridPropsMs: Double = 0
        public var barPropsCount: Int = 0
        public var maxBarPropsMs: Double = 0
        public var calloutCount: Int = 0
        public var maxCalloutMs: Double = 0

        public var textDidChangeCount: Int = 0
        public var selectionDidChangeCount: Int = 0

        public init() {}
    }

    public var isEnabled: Bool = true
    public private(set) var entries: [Entry] = []
    public private(set) var summary = Summary()
    public private(set) var committedTail: String = ""
    public var onUpdate: ((Summary) -> Void)?

    private let maxEntries: Int
    private let maxCommittedTailChars = 120
    private let stallThresholdMs: Double = 4.0
    private var sessionOriginTimestamp: TimeInterval?
    private var nextTouchNumber: Int = 1
    private var touchNumbers: [ObjectIdentifier: Int] = [:]
    private var lagSamplesMs: [Double] = []
    private var dwellSamplesMs: [Double] = []

    public init(maxEntries: Int = 600) {
        self.maxEntries = maxEntries
    }

    public func touchNumber(for touchID: ObjectIdentifier) -> Int {
        if let existing = touchNumbers[touchID] {
            return existing
        }
        let number = nextTouchNumber
        nextTouchNumber += 1
        touchNumbers[touchID] = number
        return number
    }

    public func releaseTouchNumber(for touchID: ObjectIdentifier) {
        touchNumbers.removeValue(forKey: touchID)
    }

    public func recordDeliveryLag(_ lagMs: Double) {
        guard isEnabled else { return }
        if lagMs > summary.maxLagMs {
            summary.maxLagMs = lagMs
        }
        lagSamplesMs.append(lagMs)
        if lagSamplesMs.count > 1000 {
            lagSamplesMs.removeFirst(lagSamplesMs.count - 1000)
        }
    }

    public func recordDwell(_ dwellMs: Double) {
        guard isEnabled, dwellMs >= 0 else { return }
        dwellSamplesMs.append(dwellMs)
        if dwellSamplesMs.count > 1000 {
            dwellSamplesMs.removeFirst(dwellSamplesMs.count - 1000)
        }
    }

    public func recordGateDelay(_ delayMs: Double) {
        guard isEnabled else { return }
        if delayMs > summary.maxGateDelayMs {
            summary.maxGateDelayMs = delayMs
        }
    }

    public func recordFrameSample(
        frameMs: Double,
        targetFrameMs: Double,
        timestamp: TimeInterval
    ) {
        guard isEnabled else { return }
        if targetFrameMs > 0 {
            summary.refreshHz = Int((1000.0 / targetFrameMs).rounded())
        }
        if frameMs > summary.maxFrameMs {
            summary.maxFrameMs = frameMs
        }
        let hitchThresholdMs = max(16.7, targetFrameMs * 1.6)
        if frameMs >= hitchThresholdMs {
            let excessMs = max(0, frameMs - targetFrameMs)
            summary.totalHitchMs += excessMs
            let droppedFrames = targetFrameMs > 0 ? max(1, Int((frameMs / targetFrameMs).rounded()) - 1) : 1
            record(
                kind: .hitch,
                touchID: nil,
                timestamp: timestamp,
                point: .zero,
                detail: String(format: "dt=%.1fms dropped=%d", frameMs, droppedFrames)
            )
        }
    }

    public func recordHostCallback(_ kind: HostCallbackKind) {
        guard isEnabled else { return }
        switch kind {
        case .textDidChange:
            summary.textDidChangeCount += 1
        case .selectionDidChange:
            summary.selectionDidChangeCount += 1
        }
    }

    public func recordLatency(
        category: LatencyCategory,
        durationMs: Double,
        timestamp: TimeInterval,
        detail: String = ""
    ) {
        guard isEnabled else { return }

        switch category {
        case .feedback:
            if durationMs > summary.maxFeedbackMs { summary.maxFeedbackMs = durationMs }
        case .commit:
            if durationMs > summary.maxCommitMs { summary.maxCommitMs = durationMs }
        case .syncHost:
            if durationMs > summary.maxSyncHostMs { summary.maxSyncHostMs = durationMs }
        case .textChecker:
            if durationMs > summary.maxTextCheckerMs { summary.maxTextCheckerMs = durationMs }
        case .gridLayout:
            summary.gridLayoutCount += 1
            if durationMs > summary.maxGridLayoutMs { summary.maxGridLayoutMs = durationMs }
        case .gridProps:
            summary.gridPropsCount += 1
            if durationMs > summary.maxGridPropsMs { summary.maxGridPropsMs = durationMs }
        case .barProps:
            summary.barPropsCount += 1
            if durationMs > summary.maxBarPropsMs { summary.maxBarPropsMs = durationMs }
        case .callout:
            summary.calloutCount += 1
            if durationMs > summary.maxCalloutMs { summary.maxCalloutMs = durationMs }
        }

        if durationMs >= stallThresholdMs {
            let formattedDur = String(format: "%.1fms", durationMs)
            let fullDetail = detail.isEmpty
                ? "\(category.rawValue)=\(formattedDur)"
                : "\(category.rawValue)=\(formattedDur) \(detail)"
            record(
                kind: .stall,
                touchID: nil,
                timestamp: timestamp,
                point: .zero,
                detail: fullDetail
            )
        }
    }

    public func recordHitTestTouch() {
        guard isEnabled else { return }
        summary.hitTestTouches += 1
    }

    public func recordWindowBegan(hasView: Bool) {
        guard isEnabled else { return }
        summary.windowBegan += 1
        if !hasView {
            summary.windowNilView += 1
        }
        onUpdate?(summary)
    }

    public func recordCommittedText(_ text: String) {
        guard isEnabled, !text.isEmpty else { return }
        committedTail.append(text)
        if committedTail.count > maxCommittedTailChars {
            committedTail.removeFirst(committedTail.count - maxCommittedTailChars)
        }
    }

    public func recordCommittedBackspace(count: Int = 1) {
        guard isEnabled, count > 0, !committedTail.isEmpty else { return }
        let removeCount = min(count, committedTail.count)
        committedTail.removeLast(removeCount)
    }

    public func record(
        kind: EventKind,
        touchID: ObjectIdentifier?,
        timestamp: TimeInterval,
        point: CGPoint,
        keyID: KeyID? = nil,
        detail: String = "",
        isCommit: Bool = false
    ) {
        guard isEnabled else { return }

        let origin: TimeInterval
        if let existing = sessionOriginTimestamp {
            origin = existing
        } else {
            sessionOriginTimestamp = timestamp
            origin = timestamp
        }

        let elapsedMs = max(0, (timestamp - origin) * 1000.0)
        let number = touchID.map { touchNumber(for: $0) } ?? 0

        let entry = Entry(
            elapsedMs: elapsedMs,
            kind: kind,
            touchNumber: number,
            point: point,
            keyID: keyID?.rawValue ?? "-",
            detail: detail
        )

        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }

        switch kind {
        case .down: summary.totalDowns += 1
        case .downMiss: summary.misses += 1
        case .rollover: summary.rollovers += 1
        case .slide: summary.slides += 1
        case .cancel: summary.cancels += 1
        case .probeOnly: summary.probeOnly += 1
        case .hitOther: summary.hitOther += 1
        case .unmatchedHit: summary.unmatchedHits += 1
        case .stall: summary.stalls += 1
        case .hitch: summary.hitches += 1
        case .orphanUp: summary.orphanUps += 1
        case .ghostTouch: summary.ghostTouches += 1
        case .up, .mode, .planeSwitch: break
        }
        if isCommit {
            summary.commits += 1
        }

        onUpdate?(summary)
    }

    public func clear() {
        entries.removeAll(keepingCapacity: true)
        summary = Summary()
        committedTail = ""
        sessionOriginTimestamp = nil
        nextTouchNumber = 1
        touchNumbers.removeAll(keepingCapacity: true)
        lagSamplesMs.removeAll(keepingCapacity: true)
        dwellSamplesMs.removeAll(keepingCapacity: true)
        onUpdate?(summary)
    }

    /// Formats a compact, paste-friendly report to share for debugging.
    public func formattedReport(
        gridSize: CGSize,
        plane: KeyboardPlane,
        hasFullAccess: Bool? = nil,
        viewMultiTouchSummary: String? = nil,
        recognizers: [String] = [],
        hostContextTail: String? = nil
    ) -> String {
        var lines: [String] = []
        let accessLabel = hasFullAccess.map { $0 ? "true" : "false" } ?? "preview"
        lines.append(
            String(
                format: "# Keyboard2 Touch Trace (grid=%.0fx%.0f, plane=%@, fullAccess=%@)",
                gridSize.width,
                gridSize.height,
                plane.rawValue,
                accessLabel
            )
        )
        lines.append(
            "# summary: downs=\(summary.totalDowns) commits=\(summary.commits) rollovers=\(summary.rollovers) slides=\(summary.slides) misses=\(summary.misses) cancels=\(summary.cancels) probeOnly=\(summary.probeOnly) hitTests=\(summary.hitTestTouches) unmatchedHits=\(summary.unmatchedHits) hitOther=\(summary.hitOther) winBegan=\(summary.windowBegan) winNilView=\(summary.windowNilView) stalls=\(summary.stalls) hitches=\(summary.hitches) orphanUps=\(summary.orphanUps) ghosts=\(summary.ghostTouches)"
        )
        lines.append(
            String(
                format: "# perf: maxLag=%.1fms maxGate=%.1fms maxFeedback=%.1fms maxCommit=%.1fms maxSync=%.1fms maxChecker=%.1fms maxFrame=%.1fms totalHitch=%.1fms hz=%d textDidChange=%d selDidChange=%d",
                summary.maxLagMs,
                summary.maxGateDelayMs,
                summary.maxFeedbackMs,
                summary.maxCommitMs,
                summary.maxSyncHostMs,
                summary.maxTextCheckerMs,
                summary.maxFrameMs,
                summary.totalHitchMs,
                summary.refreshHz,
                summary.textDidChangeCount,
                summary.selectionDidChangeCount
            )
        )
        lines.append(
            String(
                format: "# ui_perf: gridLayout=%dx(max=%.1fms) gridProps=%dx(max=%.1fms) barProps=%dx(max=%.1fms) callout=%dx(max=%.1fms)",
                summary.gridLayoutCount,
                summary.maxGridLayoutMs,
                summary.gridPropsCount,
                summary.maxGridPropsMs,
                summary.barPropsCount,
                summary.maxBarPropsMs,
                summary.calloutCount,
                summary.maxCalloutMs
            )
        )
        if !lagSamplesMs.isEmpty || !dwellSamplesMs.isEmpty {
            let sortedLag = lagSamplesMs.sorted()
            let sortedDwell = dwellSamplesMs.sorted()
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
        if let viewMultiTouchSummary, !viewMultiTouchSummary.isEmpty {
            lines.append("# views: \(viewMultiTouchSummary)")
        }
        if !recognizers.isEmpty {
            lines.append("# recognizers: \(recognizers.joined(separator: " | "))")
        }
        if !committedTail.isEmpty {
            lines.append("# committed_tail: \"\(escapeForHeader(String(committedTail.suffix(80))))\"")
        }
        if let hostContextTail {
            lines.append("# host_tail: \"\(escapeForHeader(String(hostContextTail.suffix(80))))\"")
        }
        lines.append("# t_ms     | event      | tid  | pos(x,y)       | key              | detail")

        for entry in entries {
            let t = String(format: "%8.1f", entry.elapsedMs)
            let kind = entry.kind.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
            let tid = entry.touchNumber > 0 ? String(format: "#%-3d", entry.touchNumber) : "-   "
            let pos = String(format: "(%5.1f,%5.1f)", entry.point.x, entry.point.y)
            let key = entry.keyID.padding(toLength: 16, withPad: " ", startingAt: 0)
            lines.append("\(t) | \(kind) | \(tid) | \(pos) | \(key) | \(entry.detail)")
        }

        return lines.joined(separator: "\n")
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    private func escapeForHeader(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
