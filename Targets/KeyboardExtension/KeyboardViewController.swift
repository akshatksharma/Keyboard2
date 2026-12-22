import KeyboardCore
import KeyboardUI
import QuartzCore
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let themeStore = KeyboardThemeStore()
    private let suggestionProvider = UITextCheckerSuggestionProvider()
    private var proxyAdapter: UITextDocumentProxyAdapter!
    private var keyboardController: KeyboardController!
    private var keyboardInputView: KeyboardInputView!
    private var didLoadLexicon = false
    private var postFirstFrameWork: DispatchWorkItem?

    /// Exposes an on-demand bug button in TestFlight builds while keeping diagnostics OFF by default
    /// (zero 120Hz CADisplayLink or trace overhead during normal typing). Tap once to start recording,
    /// tap again to copy trace & stop; long-press to dump trace into the text field.
    private let showDebugTraceButton = true

    /// Replaces UIKit's default root `UIInputView` with `ExtensionRootInputView` conforming to
    /// `UIInputViewAudioFeedback` so `UIDevice.current.playInputClick()` actually plays system key clicks.
    override func loadView() {
        super.loadView()
        let system = inputView
        let root = ExtensionRootInputView(
            frame: system?.frame ?? .zero,
            inputViewStyle: system?.inputViewStyle ?? .keyboard
        )
        root.allowsSelfSizing = system?.allowsSelfSizing ?? false
        root.autoresizingMask = system?.autoresizingMask ?? []
        root.translatesAutoresizingMaskIntoConstraints = system?.translatesAutoresizingMaskIntoConstraints ?? true
        inputView = root
        if viewIfLoaded !== root {
            view = root
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        proxyAdapter = UITextDocumentProxyAdapter(viewController: self)
        keyboardController = KeyboardController(
            documentProxy: proxyAdapter,
            theme: themeStore.loadSelectedTheme(),
            suggestionProvider: suggestionProvider
        )

        // Diagnostics default to OFF so normal typing runs with zero CADisplayLink or trace overhead.
        let traceRecorder = TouchTraceRecorder(isEnabled: false)
        keyboardInputView = KeyboardInputView(
            controller: keyboardController,
            traceRecorder: traceRecorder
        )
        keyboardInputView.inputModeSwitchButton.addTarget(
            self,
            action: #selector(handleInputModeList(from:with:)),
            for: .allTouchEvents
        )

        suggestionProvider.onQueryMeasured = { [weak self] durationMs, timestamp, prefix in
            guard let self, self.keyboardInputView.diagnosticsEnabled else { return }
            self.keyboardInputView.traceRecorder.recordLatency(
                category: .textChecker,
                durationMs: durationMs,
                timestamp: timestamp,
                detail: "prefix=\(prefix)"
            )
        }

        if showDebugTraceButton {
            keyboardInputView.onDebugTraceTap = { [weak self] in
                self?.toggleOrCopyTouchTrace()
            }
            keyboardInputView.onDebugTraceLongPress = { [weak self] in
                self?.dumpTouchTraceIntoTextField()
            }
        }

        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.addSubview(keyboardInputView)
        NSLayoutConstraint.activate([
            keyboardInputView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardInputView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardInputView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardInputView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // Tell iOS this keyboard provides its own dictation affordance so the system hides
        // the bottom-right chin dictation microphone button.
        hasDictationKey = true

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.keyboardController.syncHostContext()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        hasDictationKey = true
        keyboardInputView.feedbackGenerator.isEnabled = hasFullAccess
        keyboardInputView.feedbackGenerator.prepare()
        keyboardController.updateNeedsGlobeKey(needsInputModeSwitchKey)
        keyboardController.updateTheme(themeStore.loadSelectedTheme())
        keyboardController.syncHostContext()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasDictationKey = true

        // Clear delaysTouchesBegan on the keyboard window's system gesture gates so non-grid
        // controls (Globe button, suggestion strip) also avoid ~80-170ms edge delays.
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }

        schedulePostFirstFrameWarmup()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        postFirstFrameWork?.cancel()
        postFirstFrameWork = nil
        keyboardInputView.cancelActiveTouches()
        keyboardInputView.feedbackGenerator.tearDown()
        keyboardController.cancelPendingWork()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        postFirstFrameWork?.cancel()
        postFirstFrameWork = nil
        keyboardInputView.cancelActiveTouches()
        keyboardInputView.handleMemoryWarning()
        suggestionProvider.clearCaches()
        keyboardController.cancelPendingWork()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        let traceEnabled = keyboardInputView.diagnosticsEnabled
        if traceEnabled {
            keyboardInputView.traceRecorder.recordHostCallback(.textDidChange)
        }
        let start = traceEnabled ? CACurrentMediaTime() : 0
        keyboardController.updateNeedsGlobeKey(needsInputModeSwitchKey)
        keyboardController.handleHostTextDidChange()
        if traceEnabled {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            keyboardInputView.traceRecorder.recordLatency(
                category: .syncHost,
                durationMs: durationMs,
                timestamp: start,
                detail: "src=textDidChange"
            )
        }
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        let traceEnabled = keyboardInputView.diagnosticsEnabled
        if traceEnabled {
            keyboardInputView.traceRecorder.recordHostCallback(.selectionDidChange)
        }
        let start = traceEnabled ? CACurrentMediaTime() : 0
        keyboardController.handleHostSelectionDidChange()
        if traceEnabled {
            let durationMs = (CACurrentMediaTime() - start) * 1000.0
            keyboardInputView.traceRecorder.recordLatency(
                category: .syncHost,
                durationMs: durationMs,
                timestamp: start,
                detail: "src=selectionDidChange"
            )
        }
    }

    /// Defers `UITextChecker` cold-start warm-up and supplementary lexicon loading until ~300 ms
    /// after the first frame commits, keeping cold keyboard appearance instantaneous.
    private func schedulePostFirstFrameWarmup() {
        postFirstFrameWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.postFirstFrameWork = nil
                self.suggestionProvider.warmUp()
                guard !self.didLoadLexicon else { return }
                self.didLoadLexicon = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let lexicon = await self.requestSupplementaryLexicon()
                    self.suggestionProvider.updateLexicon(lexicon)
                }
            }
        }
        postFirstFrameWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func toggleOrCopyTouchTrace() {
        if !keyboardInputView.diagnosticsEnabled {
            keyboardInputView.traceRecorder.clear()
            keyboardInputView.diagnosticsEnabled = true
            keyboardInputView.installRootTouchProbe(on: view)
            keyboardInputView.showAccessoryStatus("Trace ON (tap bug again to copy)")
            return
        }

        let count = keyboardInputView.traceRecorder.entries.count
        guard count > 0 else {
            keyboardInputView.diagnosticsEnabled = false
            keyboardInputView.showAccessoryStatus("Trace OFF (no events)")
            return
        }
        guard hasFullAccess else {
            keyboardInputView.showAccessoryStatus("Long-press bug to paste trace")
            return
        }
        let report = keyboardInputView.formattedTraceReport(
            hasFullAccess: hasFullAccess,
            hostContextTail: textDocumentProxy.documentContextBeforeInput
        )
        UIPasteboard.general.string = report
        keyboardInputView.diagnosticsEnabled = false
        keyboardInputView.showAccessoryStatus("Copied \(count) events (Trace OFF)")
    }

    private func dumpTouchTraceIntoTextField() {
        let count = keyboardInputView.traceRecorder.entries.count
        guard count > 0 else {
            keyboardInputView.traceRecorder.clear()
            keyboardInputView.diagnosticsEnabled = true
            keyboardInputView.installRootTouchProbe(on: view)
            keyboardInputView.showAccessoryStatus("Trace ON (type then long-press)")
            return
        }
        let report = keyboardInputView.formattedTraceReport(
            hasFullAccess: hasFullAccess,
            hostContextTail: textDocumentProxy.documentContextBeforeInput
        )
        textDocumentProxy.insertText("\n" + report + "\n")
        keyboardInputView.traceRecorder.clear()
        keyboardInputView.diagnosticsEnabled = false
        keyboardInputView.showAccessoryStatus("Dumped \(count) events (Trace OFF)")
    }
}
