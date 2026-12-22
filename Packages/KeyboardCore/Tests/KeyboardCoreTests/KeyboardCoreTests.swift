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

    @Test("Disabled recorder skips autoclosure detail evaluation and preserves circular wrap order")
    func disabledAutoclosureAndCircularWrap() {
        let disabled = TouchTraceRecorder(maxEntries: 4, isEnabled: false)
        var evaluated = false
        disabled.record(
            kind: .down,
            touchID: nil,
            timestamp: 1.0,
            point: .zero,
            detail: {
                evaluated = true
                return "should_not_run"
            }()
        )
        disabled.recordLatency(
            category: .commit,
            durationMs: 9.0,
            timestamp: 1.1,
            detail: {
                evaluated = true
                return "should_not_run"
            }()
        )
        #expect(!evaluated)
        #expect(disabled.entries.isEmpty)
        #expect(disabled.summary.totalDowns == 0)

        let wrapped = TouchTraceRecorder(maxEntries: 3, isEnabled: true)
        for i in 1...5 {
            wrapped.record(
                kind: .down,
                touchID: nil,
                timestamp: Double(i),
                point: .zero,
                detail: "ev\(i)"
            )
        }
        #expect(wrapped.entries.map(\.detail) == ["ev3", "ev4", "ev5"])
    }
}

@Suite("HostShadowText & Echo Filtering")
@MainActor
struct HostShadowTextTests {
    /// Simulates a WebView/Spotlight proxy whose `contextBeforeInput` lags behind `insertText` / `deleteBackward`.
    @MainActor
    final class LaggingTextDocumentProxy: TextDocumentProxying {
        var reportedBefore: String?
        var reportedAfter: String?
        var selectedText: String?
        var reportedHasText: Bool = false
        var documentIdentifier: UUID?
        var traits: TextInputTraits = .default
        var insertedLog: [String] = []
        var deleteCount: Int = 0

        var contextBeforeInput: String? { reportedBefore }
        var contextAfterInput: String? { reportedAfter }
        var hasText: Bool { reportedHasText }

        func insertText(_ text: String) {
            insertedLog.append(text)
            // Intentionally does NOT update reportedBefore yet to simulate async host lag.
        }

        func deleteBackward() {
            deleteCount += 1
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {}
    }

    @Test("Shadow buffer preserves expected typing context while host lags and filters own echoes")
    func laggingProxyAndOwnEchoFiltering() {
        var now = Date(timeIntervalSince1970: 5_000)
        let proxy = LaggingTextDocumentProxy()
        proxy.documentIdentifier = UUID()
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { now })
        let hKey = KeyboardKey(id: KeyID("h"), action: .character(lower: "h", upper: "H"))
        let iKey = KeyboardKey(id: KeyID("i"), action: .character(lower: "i", upper: "I"))

        // Auto-caps on empty field, then type "H" while proxy still reports nil & hasText == false.
        #expect(controller.shiftState == .uppercase)
        controller.commit(hKey)
        #expect(proxy.insertedLog == ["H"])
        #expect(controller.typingContext == "H")
        #expect(controller.shiftState == .lowercase)

        // Stale async textDidChange arrives while proxy still hasn't updated: treated as own echo, must NOT re-arm auto-caps.
        now = now.addingTimeInterval(0.05)
        controller.handleHostTextDidChange()
        #expect(controller.shiftState == .lowercase)
        #expect(controller.typingContext == "H")

        // Type "i" while proxy is still behind; shadow chains "H" -> "Hi".
        controller.commit(iKey)
        #expect(proxy.insertedLog == ["H", "i"])
        #expect(controller.typingContext == "Hi")

        // Host catches up and fires textDidChange + selectionDidChange echoes.
        proxy.reportedBefore = "Hi"
        proxy.reportedHasText = true
        now = now.addingTimeInterval(0.05)
        controller.handleHostTextDidChange()
        controller.handleHostSelectionDidChange()
        #expect(controller.typingContext == "Hi")
        #expect(controller.shiftState == .lowercase)

        // External Send clears the field -> NOT an own echo, re-arms sentence auto-caps.
        proxy.reportedBefore = nil
        proxy.reportedHasText = false
        now = now.addingTimeInterval(0.05)
        controller.handleHostTextDidChange()
        #expect(controller.typingContext == nil)
        #expect(controller.shiftState == .uppercase)
    }

    @Test("Manual un-shift is preserved across own edit echoes and cleared on external edits")
    func manualUnshiftPreservedAcrossEcho() {
        var now = Date(timeIntervalSince1970: 6_000)
        let proxy = MockTextDocumentProxy(beforeCursor: "Hello.")
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { now })
        let spaceKey = KeyboardKey(id: KeyID("space"), action: .space, role: .space)
        let aKey = KeyboardKey(id: KeyID("a"), action: .character(lower: "a", upper: "A"))

        controller.commit(spaceKey)
        #expect(controller.shiftState == .uppercase)

        // Touch-down un-shift before the async echo of Space arrives.
        controller.beginShiftPress()
        controller.endShiftPress()
        #expect(controller.shiftState == .lowercase)

        // Echo of our own Space edit must NOT re-arm auto-caps over manual un-shift.
        now = now.addingTimeInterval(0.05)
        controller.handleHostTextDidChange()
        #expect(controller.shiftState == .lowercase)

        // Typing 'a' emits lowercase 'a'; echo textDidChange keeps lowercase.
        controller.commit(aKey)
        #expect(proxy.beforeCursor == "Hello. a")
        now = now.addingTimeInterval(0.05)
        controller.handleHostTextDidChange()
        #expect(controller.shiftState == .lowercase)

        // External edit clears document -> re-arms auto-caps.
        proxy.beforeCursor = ""
        controller.handleHostTextDidChange()
        #expect(controller.shiftState == .uppercase)
    }
}

@Suite("ShiftStateMachine")
struct ShiftStateMachineTests {
    @Test("Touch-down shift, chorded hold-and-type, double-tap caps lock, and caps lock release")
    func shiftTransitions() {
        var machine = ShiftStateMachine()
        #expect(machine.effectiveState == .lowercase)

        // Instant touch-down engages uppercase.
        machine.shiftDown(now: 1.0)
        #expect(machine.effectiveState == .uppercase)
        #expect(machine.isHeld)

        // Hold Shift + type multiple letters -> stays shifted while held, returns to lowercase on release.
        machine.didType()
        #expect(machine.effectiveState == .uppercase)
        machine.didType()
        #expect(machine.effectiveState == .uppercase)
        machine.shiftUp()
        #expect(machine.effectiveState == .lowercase)

        // Tap 1 + Tap 2 within 0.35s engages Caps Lock.
        machine.shiftDown(now: 2.0)
        machine.shiftUp()
        #expect(machine.effectiveState == .uppercase)
        machine.shiftDown(now: 2.2)
        machine.shiftUp()
        #expect(machine.effectiveState == .capsLock)

        // Typing keeps Caps Lock active.
        machine.didType()
        #expect(machine.effectiveState == .capsLock)

        // Single tap turns Caps Lock off.
        machine.shiftDown(now: 3.0)
        machine.shiftUp()
        #expect(machine.effectiveState == .lowercase)
    }
}

@Suite("SmartSpace, SmartPunctuation & DeleteSwipe")
@MainActor
struct SmartInputBehaviorTests {
    @Test("Suggestion trailing space is swallowed by Space, absorbed by comma, and doubles into period")
    func smartSpaceAfterSuggestion() {
        var now = Date(timeIntervalSince1970: 7_000)
        let proxy = MockTextDocumentProxy(beforeCursor: "Hello wor")
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { now })
        let spaceKey = KeyboardKey(id: KeyID("space"), action: .space, role: .space)
        let commaKey = KeyboardKey(id: KeyID("comma"), action: .symbol(","))

        controller.selectSuggestion(TextSuggestion(text: "world"))
        #expect(proxy.beforeCursor == "Hello world ")

        // Immediate Space is swallowed instead of inserting a double space.
        controller.commit(spaceKey)
        #expect(proxy.beforeCursor == "Hello world ")

        // Quick second Space converts the trailing space into ". ".
        now = now.addingTimeInterval(0.2)
        controller.commit(spaceKey)
        #expect(proxy.beforeCursor == "Hello world. ")

        // Clause-closing comma right after a suggestion absorbs the trailing space.
        proxy.beforeCursor = "Hello wor"
        controller.handleHostTextDidChange()
        controller.selectSuggestion(TextSuggestion(text: "world"))
        #expect(proxy.beforeCursor == "Hello world ")
        controller.commit(commaKey)
        #expect(proxy.beforeCursor == "Hello world,")
    }

    @Test("Mid-sentence held space avoids doubling before existing space and emits before next word")
    func midSentenceHeldSpace() {
        var now = Date(timeIntervalSince1970: 8_000)
        let proxy = MockTextDocumentProxy(beforeCursor: "black", afterCursor: " fox")
        let controller = KeyboardController(documentProxy: proxy, nowProvider: { now })
        let spaceKey = KeyboardKey(id: KeyID("space"), action: .space, role: .space)
        let cKey = KeyboardKey(id: KeyID("c"), action: .character(lower: "c", upper: "C"))
        let commaKey = KeyboardKey(id: KeyID("comma"), action: .symbol(","))

        // Space before " fox" holds the space instead of creating "black  fox".
        controller.commit(spaceKey)
        #expect(proxy.beforeCursor == "black")
        #expect(proxy.fullText == "black fox")

        // Typing next word emits the held space first.
        controller.commit(cKey)
        #expect(proxy.fullText == "black c fox")

        // Held space before punctuation attaches punctuation cleanly without space.
        proxy.beforeCursor = "black"
        proxy.afterCursor = " fox"
        controller.handleHostTextDidChange()
        controller.commit(spaceKey)
        controller.commit(commaKey)
        #expect(proxy.fullText == "black, fox")

        // Double-space while holding before " fox" inserts "." cleanly.
        proxy.beforeCursor = "black"
        proxy.afterCursor = " fox"
        controller.handleHostTextDidChange()
        controller.commit(spaceKey)
        now = now.addingTimeInterval(0.2)
        controller.commit(spaceKey)
        #expect(proxy.fullText == "black. fox")
    }

    @Test("Smart curly quotes and em-dash apply in prose fields and opt out in URL fields")
    func smartQuotesAndDashes() {
        let proxy = MockTextDocumentProxy(beforeCursor: "")
        let controller = KeyboardController(documentProxy: proxy)
        let quoteKey = KeyboardKey(id: KeyID("quote"), action: .symbol("\""))
        let apostropheKey = KeyboardKey(id: KeyID("apos"), action: .symbol("'"))
        let dashKey = KeyboardKey(id: KeyID("dash"), action: .symbol("-"))
        let hKey = KeyboardKey(id: KeyID("h"), action: .character(lower: "h", upper: "H"))
        let iKey = KeyboardKey(id: KeyID("i"), action: .character(lower: "i", upper: "I"))

        controller.commit(quoteKey)
        controller.commit(hKey)
        controller.commit(iKey)
        controller.commit(quoteKey)
        #expect(proxy.beforeCursor == "\u{201C}hi\u{201D}")

        // Double hyphen collapses into em-dash.
        controller.commit(dashKey)
        controller.commit(dashKey)
        #expect(proxy.beforeCursor == "\u{201C}hi\u{201D}\u{2014}")

        // Apostrophe on numeric plane returns to alphabetic plane.
        controller.setPlane(.numeric)
        controller.commit(apostropheKey)
        #expect(controller.plane == .alphabetic)

        // URL field keeps straight quotes and double hyphens verbatim.
        let urlProxy = MockTextDocumentProxy(
            beforeCursor: "",
            traits: TextInputTraits(keyboardType: .url)
        )
        let urlController = KeyboardController(documentProxy: urlProxy)
        urlController.commit(quoteKey)
        urlController.commit(dashKey)
        urlController.commit(dashKey)
        #expect(urlProxy.beforeCursor == "\"--")
    }

    @Test("Double-space period follows closing wrappers and DeleteSwipe deletes/restores words")
    func doubleSpaceWrapperAndDeleteSwipe() {
        #expect(TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "(hello) ",
            fieldType: .default,
            elapsedSinceLastSpace: 0.2
        ))
        #expect(TextInputRules.shouldInsertPeriodForDoubleSpace(
            contextBefore: "hi\u{201D} ",
            fieldType: .default,
            elapsedSinceLastSpace: 0.2
        ))

        let proxy = MockTextDocumentProxy(beforeCursor: "Hello, world! ")
        let controller = KeyboardController(documentProxy: proxy)

        let first = controller.deleteSwipeWord()
        #expect(first == "world! ")
        #expect(proxy.beforeCursor == "Hello, ")

        let second = controller.deleteSwipeWord()
        #expect(second == "Hello, ")
        #expect(proxy.beforeCursor == "")

        // Sliding back right restores popped chunks in reverse order.
        if let second { controller.restoreDeletedText(second) }
        if let first { controller.restoreDeletedText(first) }
        #expect(proxy.beforeCursor == "Hello, world! ")
    }
}

@Suite("Apple Layout Geometry, Trackpad & Worker")
struct GeometryAndEngineTests {
    @Test("Per-device Apple metrics, constrained height fitting, and Spacebar upper-gap ownership")
    func appleMetricsAndSpacebarGap() {
        let regular26 = KeyboardLayoutMetrics.metrics(
            forWidth: 393,
            isCompactHeight: false,
            screenSize: CGSize(width: 393, height: 852),
            osMajorVersion: 26
        )
        #expect(regular26 == .portraitRegularIOS26)
        #expect(regular26.totalHeight == 260)

        let large27 = KeyboardLayoutMetrics.metrics(
            forWidth: 440,
            isCompactHeight: false,
            screenSize: CGSize(width: 440, height: 956),
            osMajorVersion: 27
        )
        #expect(large27 == .portraitLargeIOS27)
        #expect(large27.totalHeight == 272)

        let fitted = regular26.fitted(toHeight: 240)
        #expect(fitted.accessoryBarHeight == KeyboardLayoutMetrics.minimumBarHeight)
        #expect(abs(fitted.totalHeight - 240) < 0.01)

        // Spacebar owns 100% of the Row 3 -> Row 4 gap beneath letters sitting above Spacebar,
        // while Return/123 keep the 50/50 split with keys above them.
        let layout = KeyboardLayoutProvider.layout(for: .alphabetic, keyboardType: .default, needsGlobeKey: false)
        let size = CGSize(width: 393, height: regular26.gridHeight)
        let attrs = KeyboardLayoutCalculator.attributes(for: layout, in: size, metrics: regular26)
        let space = attrs.first { $0.key.action == .space }
        let bKey = attrs.first { $0.key.id == KeyID("letter.b") }
        let mKey = attrs.first { $0.key.id == KeyID("letter.m") }

        #expect(space?.gapHitFrame != nil)
        if let space, let bKey, let mKey {
            // Point 2pt below B's visual bottom edge (inside upper half of row gap) hits Spacebar, not B.
            let belowB = CGPoint(x: bKey.visualFrame.midX, y: bKey.visualFrame.maxY + 2.0)
            #expect(!bKey.contains(belowB))
            #expect(space.contains(belowB))

            // Point 2pt below M's visual bottom edge (over Return, not Spacebar) still hits M.
            let belowM = CGPoint(x: mKey.visualFrame.midX, y: mKey.visualFrame.maxY + 2.0)
            #expect(mKey.contains(belowM))
            #expect(!space.contains(belowM))
        }
    }

    @Test("TrackpadCursorEngine scales gain with speed and moves vertically across wrapped rows")
    func trackpad2DMovement() {
        #expect(TrackpadCursorEngine.gain(speed: 20) == 1.0)
        #expect(TrackpadCursorEngine.gain(speed: 1000) == 2.0)
        #expect(TrackpadCursorEngine.gain(speed: 10_000) == TrackpadCursorEngine.maxGain)

        var state = TrackpadCursorEngine.State(
            before: "first line here\nsecond line",
            after: "",
            wrapWidth: 300,
            lineHeight: 20,
            startPoint: CGPoint(x: 150, y: 150),
            startTime: 10.0
        )
        #expect(state.rows.count == 2)
        #expect(state.currentRow == 1)

        // Move straight up one row height -> jumps into row 0 with negative character offset.
        let deltaUp = state.move(to: CGPoint(x: 150, y: 128), time: 10.05)
        #expect(state.currentRow == 0)
        #expect(deltaUp < 0)
    }

    @Test("SuggestionWorker invalidates superseded generation tickets")
    @MainActor
    func suggestionWorkerTickets() {
        let worker = SuggestionWorker(execution: .immediate)
        let t1 = worker.invalidate()
        #expect(worker.isCurrent(t1))
        let t2 = worker.invalidate()
        #expect(!worker.isCurrent(t1))
        #expect(worker.isCurrent(t2))

        var delivered: [String] = []
        worker.submit({ "ok" }, completion: { delivered.append($0) })
        #expect(delivered == ["ok"])
    }
}


