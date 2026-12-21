import CoreGraphics
import Foundation
import Testing
@testable import KeyboardCore

@Suite("TextInputRules")
struct TextInputRulesTests {
    @Test("Sentence autocapitalization rules")
    func sentenceAutoCapitalization() {
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: nil, rule: .sentences))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "", rule: .sentences))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "Hello. ", rule: .sentences))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "Wait?! ", rule: .sentences))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "Hi!\" ", rule: .sentences))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "Line one\n", rule: .sentences))

        #expect(!TextInputRules.shouldAutoCapitalize(contextBefore: "Hello", rule: .sentences))
        #expect(!TextInputRules.shouldAutoCapitalize(contextBefore: "Hello ", rule: .sentences))
        #expect(!TextInputRules.shouldAutoCapitalize(contextBefore: "Hello.", rule: .sentences))
    }

    @Test("Word and all-characters autocapitalization rules")
    func wordAndAllCapsRules() {
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "hello ", rule: .words))
        #expect(!TextInputRules.shouldAutoCapitalize(contextBefore: "hel", rule: .words))
        #expect(TextInputRules.shouldAutoCapitalize(contextBefore: "abc", rule: .allCharacters))
        #expect(!TextInputRules.shouldAutoCapitalize(contextBefore: nil, rule: .none))
    }

    @Test("Double-space period insertion")
    func doubleSpacePeriod() {
        #expect(TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hello ",
            fieldType: .default,
            elapsedSinceLastSpace: 0.25
        ))
        #expect(!TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hello ",
            fieldType: .url,
            elapsedSinceLastSpace: 0.25
        ))
        #expect(!TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hello ",
            fieldType: .emailAddress,
            elapsedSinceLastSpace: 0.25
        ))
        #expect(!TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hello. ",
            fieldType: .default,
            elapsedSinceLastSpace: 0.25
        ))
        #expect(!TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hello ",
            fieldType: .default,
            elapsedSinceLastSpace: 0.9
        ))
    }

    @Test("Word deletion length calculation")
    func wordDeletionLength() {
        #expect(TextInputRules.wordDeletionLength(contextBefore: "hello world") == 5)
        #expect(TextInputRules.wordDeletionLength(contextBefore: "hello world   ") == 8)
        #expect(TextInputRules.wordDeletionLength(contextBefore: "hello\n") == 1)
    }

    @Test("Current word prefix extraction")
    func currentWordPrefix() {
        #expect(TextInputRules.currentWordPrefix(contextBefore: "Hello wor") == "wor")
        #expect(TextInputRules.currentWordPrefix(contextBefore: "don't") == "don't")
        #expect(TextInputRules.currentWordPrefix(contextBefore: "Hello ") == "")
    }
}

@Suite("KeyboardLayoutCalculator")
struct KeyboardLayoutCalculatorTests {
    @Test("Hit frames cover full width with zero dead zones across every row")
    func edgeToEdgeHitFrames() {
        let layout = KeyboardLayoutProvider.layout(
            for: .alphabetic,
            keyboardType: .default,
            needsGlobeKey: true
        )
        let metrics = KeyboardLayoutMetrics.portraitPhone
        let size = CGSize(width: 393, height: metrics.gridHeight)
        let attrs = KeyboardLayoutCalculator.attributes(for: layout, in: size, metrics: metrics)

        #expect(attrs.count == layout.flatMap { $0 }.count)

        // Group back into rows by key counts and verify contiguous hitFrame coverage from 0 to width.
        var cursor = 0
        for row in layout {
            let rowAttrs = Array(attrs[cursor..<(cursor + row.count)])
            cursor += row.count

            #expect(rowAttrs.first?.hitFrame.minX == 0)
            #expect(abs((rowAttrs.last?.hitFrame.maxX ?? 0) - size.width) < 0.001)

            for idx in 0..<(rowAttrs.count - 1) {
                #expect(abs(rowAttrs[idx].hitFrame.maxX - rowAttrs[idx + 1].hitFrame.minX) < 0.001)
            }
        }
    }

    @Test("Field-specific bottom rows add email and URL shortcuts")
    func fieldSpecificBottomRows() {
        let emailBottom = KeyboardLayoutProvider.layout(
            for: .alphabetic,
            keyboardType: .emailAddress,
            needsGlobeKey: false
        ).last ?? []
        #expect(emailBottom.contains { $0.action == .symbol("@") })
        #expect(emailBottom.contains { $0.action == .symbol(".") })

        let urlBottom = KeyboardLayoutProvider.layout(
            for: .alphabetic,
            keyboardType: .url,
            needsGlobeKey: false
        ).last ?? []
        #expect(urlBottom.contains { $0.action == .symbol("/") })
        let dotKey = urlBottom.first { $0.action == .symbol(".") }
        #expect(dotKey?.variants.contains(".com") == true)
    }
}

@Suite("KeyboardController")
@MainActor
struct KeyboardControllerTests {
    @Test("Typing auto-capitalizes first letter, then drops to lowercase")
    func autoCapsAndSingleShotShift() {
        let proxy = MockTextDocumentProxy()
        let controller = KeyboardController(documentProxy: proxy)

        #expect(controller.shiftState == .uppercase)

        let hKey = KeyboardKey(id: KeyID("h"), action: .character(lower: "h", upper: "H"))
        let iKey = KeyboardKey(id: KeyID("i"), action: .character(lower: "i", upper: "I"))

        controller.commit(hKey)
        #expect(proxy.beforeCursor == "H")
        #expect(controller.shiftState == .lowercase)

        controller.commit(iKey)
        #expect(proxy.beforeCursor == "Hi")
    }

    @Test("Manual un-shift overrides sentence auto-caps until next edit")
    func manualUnshiftOverride() {
        let proxy = MockTextDocumentProxy()
        let controller = KeyboardController(documentProxy: proxy)
        let shiftKey = KeyboardKey(id: KeyID("shift"), action: .shift, role: .system)
        let aKey = KeyboardKey(id: KeyID("a"), action: .character(lower: "a", upper: "A"))

        #expect(controller.shiftState == .uppercase)
        controller.commit(shiftKey)
        #expect(controller.shiftState == .lowercase)

        controller.commit(aKey)
        #expect(proxy.beforeCursor == "a")
    }

    @Test("Double-tap shift enables Caps Lock")
    func doubleTapCapsLock() {
        var currentTime = Date(timeIntervalSince1970: 1000)
        let proxy = MockTextDocumentProxy(beforeCursor: "hello ")
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { currentTime })
        let shiftKey = KeyboardKey(id: KeyID("shift"), action: .shift, role: .system)
        let aKey = KeyboardKey(id: KeyID("a"), action: .character(lower: "a", upper: "A"))

        #expect(controller.shiftState == .lowercase)
        controller.commit(shiftKey)
        #expect(controller.shiftState == .uppercase)

        currentTime = currentTime.addingTimeInterval(0.2)
        controller.commit(shiftKey)
        #expect(controller.shiftState == .capsLock)

        controller.commit(aKey)
        controller.commit(aKey)
        #expect(proxy.beforeCursor == "hello AA")
        #expect(controller.shiftState == .capsLock)
    }

    @Test("Double-space inserts period and re-arms autocapitalization")
    func doubleSpaceInsertsPeriod() {
        var currentTime = Date(timeIntervalSince1970: 2000)
        let proxy = MockTextDocumentProxy(beforeCursor: "Hello")
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { currentTime })
        let spaceKey = KeyboardKey(id: KeyID("space"), action: .space, role: .space)

        controller.commit(spaceKey)
        #expect(proxy.beforeCursor == "Hello ")

        currentTime = currentTime.addingTimeInterval(0.2)
        controller.commit(spaceKey)
        #expect(proxy.beforeCursor == "Hello. ")
        #expect(controller.shiftState == .uppercase)
    }

    @Test("Selecting a suggestion replaces only the current word prefix and adds trailing space")
    func selectSuggestionReplacesPrefix() {
        let proxy = MockTextDocumentProxy(beforeCursor: "Hello wor")
        let controller = KeyboardController(documentProxy: proxy)

        controller.selectSuggestion(TextSuggestion(text: "world"))
        #expect(proxy.beforeCursor == "Hello world ")
    }

    @Test("Chorded temporary shift uppercases repeated taps without accidentally engaging Caps Lock")
    func chordedShiftDoesNotTriggerCapsLock() {
        let proxy = MockTextDocumentProxy(beforeCursor: "hello ")
        let controller = KeyboardController(documentProxy: proxy)
        let aKey = KeyboardKey(id: KeyID("a"), action: .character(lower: "a", upper: "A"))
        let bKey = KeyboardKey(id: KeyID("b"), action: .character(lower: "b", upper: "B"))

        controller.engageTemporaryShift()
        controller.commit(aKey)
        controller.engageTemporaryShift()
        controller.commit(bKey)

        #expect(proxy.beforeCursor == "hello AB")
        #expect(controller.shiftState == .lowercase)
    }
}

@Suite("TouchTraceRecorder")
@MainActor
struct TouchTraceRecorderTests {
    @Test("Records summary counts, enforces ring buffer cap, and formats compact report")
    func traceRecordingAndFormatting() {
        let recorder = TouchTraceRecorder(maxEntries: 3)
        let t1 = NSObject()
        let id1 = ObjectIdentifier(t1)

        recorder.record(kind: .down, touchID: id1, timestamp: 10.0, point: CGPoint(x: 50, y: 20), keyID: KeyID("letter.e"), detail: "active=1")
        recorder.record(kind: .rollover, touchID: id1, timestamp: 10.025, point: CGPoint(x: 50, y: 20), keyID: KeyID("letter.e"), detail: "flushed_before=space", isCommit: true)
        recorder.record(kind: .downMiss, touchID: nil, timestamp: 10.040, point: CGPoint(x: 10, y: -5), detail: "outside")
        recorder.record(kind: .cancel, touchID: id1, timestamp: 10.060, point: CGPoint(x: 50, y: 20), keyID: KeyID("letter.e"), detail: "system_cancel")

        #expect(recorder.entries.count == 3)
        #expect(recorder.summary.totalDowns == 1)
        #expect(recorder.summary.commits == 1)
        #expect(recorder.summary.rollovers == 1)
        #expect(recorder.summary.misses == 1)
        #expect(recorder.summary.cancels == 1)

        let report = recorder.formattedReport(gridSize: CGSize(width: 393, height: 222), plane: .alphabetic, hasFullAccess: true)
        #expect(report.contains("grid=393x222"))
        #expect(report.contains("rollovers=1"))
        #expect(report.contains("ROLLOVER"))
        #expect(report.contains("CANCEL"))
    }

    @Test("Tracks upstream probes, latency stalls, committed vs host tail, and recognizer metadata")
    func upstreamProbesAndStallTracking() {
        let recorder = TouchTraceRecorder(maxEntries: 20)
        let t1 = NSObject()
        let id1 = ObjectIdentifier(t1)

        recorder.recordDeliveryLag(14.5)
        recorder.recordDeliveryLag(22.0)
        recorder.recordDwell(45.0)
        recorder.recordDwell(80.0)
        recorder.recordGateDelay(6.2)
        recorder.recordFrameSample(frameMs: 8.3, targetFrameMs: 8.33, timestamp: 0.9)
        recorder.recordFrameSample(frameMs: 25.0, targetFrameMs: 8.33, timestamp: 1.0)
        recorder.recordHostCallback(.textDidChange)
        recorder.recordHostCallback(.selectionDidChange)
        recorder.recordLatency(category: .feedback, durationMs: 1.5, timestamp: 1.0, detail: "letter.a")
        recorder.recordLatency(category: .gridLayout, durationMs: 1.2, timestamp: 1.01)
        recorder.recordLatency(category: .gridProps, durationMs: 0.8, timestamp: 1.02)
        recorder.recordLatency(category: .barProps, durationMs: 0.6, timestamp: 1.03)
        recorder.recordLatency(category: .callout, durationMs: 0.4, timestamp: 1.04)
        recorder.recordLatency(category: .textChecker, durationMs: 12.4, timestamp: 1.05, detail: "prefix=aks")
        recorder.recordHitTestTouch()
        recorder.recordWindowBegan(hasView: true)
        recorder.recordWindowBegan(hasView: false)
        recorder.record(kind: .probeOnly, touchID: id1, timestamp: 1.1, point: CGPoint(x: 42, y: 80), detail: "zone=inside_grid view=KeyboardGridView")
        recorder.record(kind: .unmatchedHit, touchID: nil, timestamp: 1.15, point: CGPoint(x: 42, y: 80), detail: "target=KeyboardGridView no_touchesBegan_in_80ms")
        recorder.record(kind: .hitOther, touchID: nil, timestamp: 1.2, point: CGPoint(x: 90, y: -12), detail: "target=UIButton")
        recorder.record(kind: .orphanUp, touchID: nil, timestamp: 1.3, point: CGPoint(x: 100, y: 80), detail: "end=ended")
        recorder.record(kind: .ghostTouch, touchID: nil, timestamp: 1.4, point: CGPoint(x: 200, y: 90), detail: "phase=stationary")
        recorder.recordCommittedText("hello")
        recorder.recordCommittedBackspace(count: 1)
        recorder.recordCommittedText("p")

        #expect(recorder.summary.stalls == 1)
        #expect(recorder.summary.hitches == 1)
        #expect(recorder.summary.refreshHz == 120)
        #expect(recorder.summary.gridLayoutCount == 1)
        #expect(recorder.summary.calloutCount == 1)
        #expect(recorder.summary.probeOnly == 1)
        #expect(recorder.summary.hitTestTouches == 1)
        #expect(recorder.summary.unmatchedHits == 1)
        #expect(recorder.summary.windowBegan == 2)
        #expect(recorder.summary.windowNilView == 1)
        #expect(recorder.summary.hitOther == 1)
        #expect(recorder.summary.orphanUps == 1)
        #expect(recorder.summary.ghostTouches == 1)
        #expect(recorder.summary.maxTextCheckerMs == 12.4)
        #expect(recorder.summary.textDidChangeCount == 1)
        #expect(recorder.summary.selectionDidChangeCount == 1)
        #expect(recorder.committedTail == "hellp")

        let report = recorder.formattedReport(
            gridSize: CGSize(width: 402, height: 222),
            plane: .alphabetic,
            hasFullAccess: true,
            viewMultiTouchSummary: "KeyboardGridView(mt=1) -> KeyboardInputView(mt=1)",
            recognizers: ["UIWindow:UISystemGestureGateGestureRecognizer(dB=1,dE=0,cV=1,en=1)"],
            hostContextTail: "hellp"
        )
        #expect(report.contains("probeOnly=1 hitTests=1 unmatchedHits=1 hitOther=1 winBegan=2 winNilView=1 stalls=1 hitches=1 orphanUps=1 ghosts=1"))
        #expect(report.contains("maxLag=22.0ms maxGate=6.2ms"))
        #expect(report.contains("maxChecker=12.4ms maxFrame=25.0ms"))
        #expect(report.contains("# ui_perf: gridLayout=1x(max=1.2ms)"))
        #expect(report.contains("# touch_stats: lag_p50="))
        #expect(report.contains("# views: KeyboardGridView(mt=1)"))
        #expect(report.contains("# recognizers: UIWindow:UISystemGestureGateGestureRecognizer"))
        #expect(report.contains("# committed_tail: \"hellp\""))
        #expect(report.contains("# host_tail: \"hellp\""))
    }
}

