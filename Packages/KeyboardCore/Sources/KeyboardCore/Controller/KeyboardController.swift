import Foundation
import Observation

@MainActor
@Observable
public final class KeyboardController {
    // MARK: - Structural State (tracked by layoutSubviews)

    public private(set) var plane: KeyboardPlane = .alphabetic
    public private(set) var keyboardType: KeyboardFieldType = .default
    public private(set) var needsGlobeKey: Bool = false

    // MARK: - Visual / Content State (tracked by updateProperties — zero layout pass)

    public private(set) var shiftState: ShiftState = .lowercase
    public private(set) var returnKeyType: ReturnKeyKind = .return
    public private(set) var colorScheme: KeyboardColorScheme = .light
    public private(set) var theme: KeyboardTheme
    public private(set) var suggestions: [TextSuggestion] = []
    public private(set) var isTrackpadActive: Bool = false

    // MARK: - Derived Layout

    public var currentLayout: [[KeyboardKey]] {
        KeyboardLayoutProvider.layout(
            for: plane,
            keyboardType: keyboardType,
            needsGlobeKey: needsGlobeKey
        )
    }

    // MARK: - Internal Dependencies & Ephemeral Tracking

    @ObservationIgnored private var autocapitalizationRule: AutocapitalizationRule = .sentences
    @ObservationIgnored private var autocorrectionEnabled: Bool = true
    @ObservationIgnored private weak var documentProxy: (any TextDocumentProxying)?
    @ObservationIgnored private var suggestionProvider: any TextSuggestionProviding
    @ObservationIgnored private let keyRepeatController = KeyRepeatController()
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?

    @ObservationIgnored private var didManuallyUnshift: Bool = false
    @ObservationIgnored private var lastShiftTapTime: Date?
    @ObservationIgnored private var lastSpaceTapTime: Date?
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored public weak var traceRecorder: TouchTraceRecorder?

    public init(
        documentProxy: (any TextDocumentProxying)? = nil,
        theme: KeyboardTheme = .system,
        suggestionProvider: any TextSuggestionProviding = EmptySuggestionProvider(),
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.documentProxy = documentProxy
        self.theme = theme
        self.suggestionProvider = suggestionProvider
        self.nowProvider = nowProvider
        if documentProxy != nil {
            syncHostContext()
        }
    }

    // MARK: - Configuration & Host Sync

    public func attach(documentProxy: any TextDocumentProxying) {
        self.documentProxy = documentProxy
        syncHostContext()
    }

    public func setSuggestionProvider(_ provider: any TextSuggestionProviding) {
        self.suggestionProvider = provider
        scheduleSuggestionRefresh()
    }

    public func updateTheme(_ theme: KeyboardTheme) {
        if self.theme != theme {
            self.theme = theme
        }
    }

    public func updateNeedsGlobeKey(_ needsGlobeKey: Bool) {
        if self.needsGlobeKey != needsGlobeKey {
            self.needsGlobeKey = needsGlobeKey
        }
    }

    public func updateColorScheme(_ colorScheme: KeyboardColorScheme) {
        if self.colorScheme != colorScheme {
            self.colorScheme = colorScheme
        }
    }

    public func syncHostContext() {
        guard let proxy = documentProxy else { return }
        let traits = proxy.traits

        if keyboardType != traits.keyboardType {
            keyboardType = traits.keyboardType
        }
        if returnKeyType != traits.returnKeyType {
            returnKeyType = traits.returnKeyType
        }
        if colorScheme != traits.colorScheme {
            colorScheme = traits.colorScheme
        }
        autocapitalizationRule = traits.autocapitalizationRule
        autocorrectionEnabled = traits.autocorrectionEnabled

        didManuallyUnshift = false
        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    // MARK: - Key Actions

    public func commit(_ key: KeyboardKey, overrideText: String? = nil) {
        if let overrideText {
            let text = shiftState.isShifted && key.isCharacterInput ? overrideText.uppercased() : overrideText
            insertCharacterText(text, action: key.action)
            return
        }

        switch key.action {
        case let .character(lower, upper):
            let text = shiftState.isShifted ? upper : lower
            insertCharacterText(text, action: key.action)

        case let .symbol(symbol):
            insertCharacterText(symbol, action: key.action)

        case .shift:
            handleShiftTap()

        case .backspace:
            deleteBackward(byWord: false)

        case let .planeSwitch(targetPlane, _):
            plane = targetPlane
            lastSpaceTapTime = nil
            if targetPlane == .alphabetic {
                applyAutoCapitalizationIfNeeded()
            }

        case .space:
            handleSpaceTap()

        case .return:
            lastSpaceTapTime = nil
            didManuallyUnshift = false
            documentProxy?.insertText("\n")
            traceRecorder?.recordCommittedText("\n")
            applyAutoCapitalizationIfNeeded()
            scheduleSuggestionRefresh()

        case .globe:
            // Handled natively by UIInputViewController.handleInputModeList(from:with:).
            break
        }
    }

    /// Engages single-shot uppercase for chorded "hold Shift + tap letter" without affecting
    /// double-tap Caps Lock timing.
    public func engageTemporaryShift() {
        if shiftState == .lowercase {
            shiftState = .uppercase
            didManuallyUnshift = false
        }
    }

    public func beginBackspaceRepeat(onStep: (@MainActor () -> Void)? = nil) {
        keyRepeatController.start { [weak self] byWord in
            guard let self else { return }
            self.deleteBackward(byWord: byWord)
            onStep?()
        }
    }

    public func endBackspaceRepeat() {
        keyRepeatController.stop()
    }

    public func deleteBackward(byWord: Bool = false) {
        guard let proxy = documentProxy else { return }
        lastSpaceTapTime = nil
        didManuallyUnshift = false

        let count = byWord ? TextInputRules.wordDeletionLength(contextBefore: proxy.contextBeforeInput) : 1
        for _ in 0..<count {
            proxy.deleteBackward()
        }
        traceRecorder?.recordCommittedBackspace(count: count)

        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    public func adjustCursor(by characterOffset: Int) {
        guard characterOffset != 0 else { return }
        lastSpaceTapTime = nil
        didManuallyUnshift = false
        documentProxy?.adjustTextPosition(byCharacterOffset: characterOffset)
        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    public func setTrackpadActive(_ active: Bool) {
        if isTrackpadActive != active {
            isTrackpadActive = active
        }
    }

    public func selectSuggestion(_ suggestion: TextSuggestion) {
        guard let proxy = documentProxy else { return }
        lastSpaceTapTime = nil
        didManuallyUnshift = false

        let prefix = TextInputRules.currentWordPrefix(contextBefore: proxy.contextBeforeInput)
        for _ in 0..<prefix.count {
            proxy.deleteBackward()
        }
        let inserted = suggestion.text + " "
        proxy.insertText(inserted)
        traceRecorder?.recordCommittedBackspace(count: prefix.count)
        traceRecorder?.recordCommittedText(inserted)

        if plane != .alphabetic {
            plane = .alphabetic
        }
        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    public func cancelPendingSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
    }

    public func cancelPendingWork() {
        keyRepeatController.stop()
        cancelPendingSuggestions()
    }

    // MARK: - Private Helpers

    private func insertCharacterText(_ text: String, action: KeyboardKey.Action) {
        lastSpaceTapTime = nil
        didManuallyUnshift = false
        documentProxy?.insertText(text)
        traceRecorder?.recordCommittedText(text)

        if shiftState == .uppercase {
            shiftState = .lowercase
        }
        if TextInputRules.shouldReturnToAlphabetic(afterCommitting: action, currentPlane: plane) {
            plane = .alphabetic
        }
        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    private func handleShiftTap() {
        let now = nowProvider()
        lastSpaceTapTime = nil

        switch shiftState {
        case .lowercase:
            if let last = lastShiftTapTime, now.timeIntervalSince(last) <= 0.35 {
                shiftState = .capsLock
            } else {
                shiftState = .uppercase
            }
            didManuallyUnshift = false

        case .uppercase:
            if let last = lastShiftTapTime, now.timeIntervalSince(last) <= 0.35 {
                shiftState = .capsLock
                didManuallyUnshift = false
            } else {
                shiftState = .lowercase
                didManuallyUnshift = true
            }

        case .capsLock:
            shiftState = .lowercase
            didManuallyUnshift = true
        }

        lastShiftTapTime = now
    }

    private func handleSpaceTap() {
        guard let proxy = documentProxy else { return }
        let now = nowProvider()
        didManuallyUnshift = false

        if let lastSpace = lastSpaceTapTime,
           TextInputRules.shouldInsertPeriodForDoubleSpace(
               contextBefore: proxy.contextBeforeInput,
               fieldType: keyboardType,
               elapsedSinceLastSpace: now.timeIntervalSince(lastSpace)
           ) {
            proxy.deleteBackward()
            proxy.insertText(". ")
            traceRecorder?.recordCommittedBackspace(count: 1)
            traceRecorder?.recordCommittedText(". ")
            lastSpaceTapTime = nil
        } else {
            proxy.insertText(" ")
            traceRecorder?.recordCommittedText(" ")
            lastSpaceTapTime = now
        }

        if TextInputRules.shouldReturnToAlphabetic(afterCommitting: .space, currentPlane: plane) {
            plane = .alphabetic
        }
        applyAutoCapitalizationIfNeeded()
        scheduleSuggestionRefresh()
    }

    private func applyAutoCapitalizationIfNeeded() {
        guard shiftState != .capsLock else { return }
        guard !didManuallyUnshift else { return }

        let shouldCap = TextInputRules.shouldAutoCapitalize(
            contextBefore: documentProxy?.contextBeforeInput,
            rule: autocapitalizationRule
        )
        let target: ShiftState = shouldCap ? .uppercase : .lowercase
        if shiftState != target {
            shiftState = target
        }
    }

    private func scheduleSuggestionRefresh() {
        suggestionTask?.cancel()
        guard autocorrectionEnabled else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }

        let context = documentProxy?.contextBeforeInput ?? ""
        let prefix = TextInputRules.currentWordPrefix(contextBefore: context)
        // Skip 1-char prefixes (huge cold-start UITextChecker completion cost for low value).
        guard prefix.count >= 2 else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }

        let provider = suggestionProvider
        suggestionTask = Task { [weak self] in
            do {
                // Pause-aware debounce (also cancelled on touch-down): avoids running
                // synchronous @MainActor UITextChecker queries mid-word while fingers are moving.
                try await Task.sleep(for: .milliseconds(280))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let results = await provider.suggestions(for: prefix, contextBefore: context)
            guard !Task.isCancelled, let self else { return }
            if self.suggestions != results {
                self.suggestions = results
            }
        }
    }
}
