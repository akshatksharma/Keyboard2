import KeyboardCore
import KeyboardUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let themeStore = KeyboardThemeStore()
    private let suggestionProvider = UITextCheckerSuggestionProvider()
    private var proxyAdapter: UITextDocumentProxyAdapter!
    private var keyboardController: KeyboardController!
    private var keyboardInputView: KeyboardInputView!
    private var didLoadLexicon = false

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

        #if DEBUG
        keyboardInputView.onDebugTraceTap = { [weak self] in
            self?.copyTouchTraceToPasteboard()
        }
        keyboardInputView.onDebugTraceLongPress = { [weak self] in
            self?.dumpTouchTraceIntoTextField()
        }
        #endif

        // Mount inside UIInputViewController's system-managed view rather than replacing self.inputView
        // in viewDidLoad, so UIKit sizes the width to the host keyboard container and respects our height constraint.
        view.backgroundColor = .clear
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
        keyboardController.updateNeedsGlobeKey(needsInputModeSwitchKey)
        keyboardController.syncHostContext()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        keyboardController.syncHostContext()
    }

    #if DEBUG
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
        let report = keyboardInputView.formattedTraceReport(hasFullAccess: hasFullAccess)
        UIPasteboard.general.string = report
        keyboardInputView.showAccessoryStatus("Copied trace (\(count) events)")
    }

    private func dumpTouchTraceIntoTextField() {
        let count = keyboardInputView.traceRecorder.entries.count
        guard count > 0 else {
            keyboardInputView.showAccessoryStatus("No touch events yet")
            return
        }
        let report = keyboardInputView.formattedTraceReport(hasFullAccess: hasFullAccess)
        textDocumentProxy.insertText("\n" + report + "\n")
        keyboardInputView.traceRecorder.clear()
        keyboardInputView.showAccessoryStatus("Dumped trace (\(count) events)")
    }
    #endif
}
