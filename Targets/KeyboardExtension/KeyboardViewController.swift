import KeyboardCore
import KeyboardUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private let themeStore = KeyboardThemeStore()
    private let hitZoneStore = HitZoneSettingsStore()
    private let suggestionProvider = UITextCheckerSuggestionProvider()
    private lazy var lexiconModel = LexiconNextCharacterModel.bundled(locale: "en")
    private var activeHitZoneAlgorithm: HitZoneAlgorithm?
    private var proxyAdapter: UITextDocumentProxyAdapter!
    private var keyboardController: KeyboardController!
    private var keyboardInputView: KeyboardInputView!
    private var didLoadLexicon = false
    private var postFirstFrameWork: DispatchWorkItem?

    /// Replaces UIKit's default root `UIInputView` with `ExtensionRootInputView` conforming to
    /// `UIInputViewAudioFeedback` so `UIDevice.current.playInputClick()` plays system key clicks.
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
        let initialAlgorithm = hitZoneStore.loadSelectedAlgorithm()
        activeHitZoneAlgorithm = initialAlgorithm

        keyboardController = KeyboardController(
            documentProxy: proxyAdapter,
            theme: themeStore.loadSelectedTheme(),
            suggestionProvider: suggestionProvider,
            hitZoneResolver: HitZoneResolverFactory.makeResolver(
                algorithm: initialAlgorithm,
                model: lexiconModel
            )
        )

        keyboardInputView = KeyboardInputView(controller: keyboardController)
        keyboardInputView.inputModeSwitchButton.addTarget(
            self,
            action: #selector(handleInputModeList(from:with:)),
            for: .allTouchEvents
        )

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
        syncHitZoneResolverIfNeeded()
        keyboardController.syncHostContext()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasDictationKey = true

        // Clear delaysTouchesBegan on the keyboard window's system gesture gates so non-grid
        // controls (Globe button, suggestion strip) avoid edge delays.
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
        keyboardController.purgeHitZoneCaches()
        keyboardController.cancelPendingWork()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        keyboardController.updateNeedsGlobeKey(needsInputModeSwitchKey)
        keyboardController.handleHostTextDidChange()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        keyboardController.handleHostSelectionDidChange()
    }

    private func syncHitZoneResolverIfNeeded() {
        let selected = hitZoneStore.loadSelectedAlgorithm()
        guard selected != activeHitZoneAlgorithm else { return }
        activeHitZoneAlgorithm = selected
        keyboardController.setHitZoneResolver(
            HitZoneResolverFactory.makeResolver(algorithm: selected, model: lexiconModel)
        )
    }

    /// Defers `UITextChecker` cold-start warm-up and supplementary lexicon loading until ~300 ms
    /// after the first frame commits, keeping cold keyboard appearance instantaneous.
    private func schedulePostFirstFrameWarmup() {
        postFirstFrameWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.postFirstFrameWork = nil
                self.keyboardController.warmUpHitZoneResolver()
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
}
