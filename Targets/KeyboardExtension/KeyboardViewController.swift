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

    /// Temporarily enabled in TestFlight Release builds while tuning typing feel;
    /// flip to false before App Store release.
    private let enableTouchDiagnostics = true

    override func viewDidLoad() {
        super.viewDidLoad()

        proxyAdapter = UITextDocumentProxyAdapter(viewController: self)
        keyboardController = KeyboardController(
            documentProxy: proxyAdapter,
            theme: themeStore.loadSelectedTheme(),
            suggestionProvider: suggestionProvider
        )

        keyboardInputView = KeyboardInputView(controller: keyboardController)
        keyboardInputView.inputModeSwitchButton.addTarget(
            self,
            action: #selector(handleInputModeList(from:with:)),
            for: .allTouchEvents
        )

        suggestionProvider.onQueryMeasured = { [weak self] durationMs, timestamp, prefix in
            self?.keyboardInputView.traceRecorder.recordLatency(
                category: .textChecker,
                durationMs: durationMs,
                timestamp: timestamp,
                detail: "prefix=\(prefix)"
            )
        }

        if enableTouchDiagnostics {
            keyboardInputView.onDebugTraceTap = { [weak self] in
                self?.copyTouchTraceToPasteboard()
            }
            keyboardInputView.onDebugTraceLongPress = { [weak self] in
                self?.dumpTouchTraceIntoTextField()
            }
        }

        // Mount inside UIInputViewController's system-managed view rather than replacing self.inputView
        // in viewDidLoad, so UIKit sizes the width to the host keyboard container and respects our height constraint.
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.addSubview(keyboardInputView)
        NSLayoutConstraint.activate([
            keyboardInputView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardInputView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardInputView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardInputView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // Passive root-level probe sits on UIInputViewController.view to observe every UITouch
        // entering our extension BEFORE subview hit-testing or KeyboardGridView.touchesBegan.
        keyboardInputView.installRootTouchProbe(on: view)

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

        if !didLoadLexicon {
            didLoadLexicon = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lexicon = await self.requestSupplementaryLexicon()
                self.suggestionProvider.updateLexicon(lexicon)
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasDictationKey = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        keyboardInputView.cancelActiveTouches()
        keyboardController.cancelPendingWork()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        keyboardInputView.cancelActiveTouches()
        keyboardController.cancelPendingWork()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        keyboardInputView.traceRecorder.recordHostCallback(.textDidChange)
        let start = CACurrentMediaTime()
        keyboardController.updateNeedsGlobeKey(needsInputModeSwitchKey)
        keyboardController.syncHostContext()
        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        keyboardInputView.traceRecorder.recordLatency(
            category: .syncHost,
            durationMs: durationMs,
            timestamp: start,
            detail: "src=textDidChange"
        )
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        keyboardInputView.traceRecorder.recordHostCallback(.selectionDidChange)
        let start = CACurrentMediaTime()
        keyboardController.syncHostContext()
        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        keyboardInputView.traceRecorder.recordLatency(
            category: .syncHost,
            durationMs: durationMs,
            timestamp: start,
            detail: "src=selectionDidChange"
        )
    }

    private func copyTouchTraceToPasteboard() {
        let count = keyboardInputView.traceRecorder.entries.count
        guard count > 0 else {
            keyboardInputView.showAccessoryStatus("No touch events yet")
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
        keyboardInputView.showAccessoryStatus("Copied trace (\(count) events)")
    }

    private func dumpTouchTraceIntoTextField() {
        let count = keyboardInputView.traceRecorder.entries.count
        guard count > 0 else {
            keyboardInputView.showAccessoryStatus("No touch events yet")
            return
        }
        let report = keyboardInputView.formattedTraceReport(
            hasFullAccess: hasFullAccess,
            hostContextTail: textDocumentProxy.documentContextBeforeInput
        )
        textDocumentProxy.insertText("\n" + report + "\n")
        keyboardInputView.traceRecorder.clear()
        keyboardInputView.showAccessoryStatus("Dumped trace (\(count) events)")
    }
}
