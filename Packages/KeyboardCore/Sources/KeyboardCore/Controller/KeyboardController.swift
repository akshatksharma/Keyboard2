import CoreGraphics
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
    /// Monotonically incremented whenever text context or hit-zone strategy changes;
    /// observed only by opt-in debug overlays so normal typing incurs zero layout/render churn.
    public private(set) var hitZoneDisplayVersion: UInt64 = 0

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
    @ObservationIgnored private var smartQuotesEnabled: Bool = true
    @ObservationIgnored private var smartDashesEnabled: Bool = true
    @ObservationIgnored private var isSecureTextEntry: Bool = false
    @ObservationIgnored private var enablesReturnKeyAutomatically: Bool = false

    @ObservationIgnored private weak var documentProxy: (any TextDocumentProxying)?
    @ObservationIgnored private var suggestionProvider: any TextSuggestionProviding
    @ObservationIgnored private var hitZoneResolver: any KeyHitZoneResolving
    @ObservationIgnored private var localeIdentifier: String = "en"
    @ObservationIgnored private let suggestionWorker: SuggestionWorker
    @ObservationIgnored private let keyRepeatController = KeyRepeatController()
    @ObservationIgnored private var suggestionDebounceWork: DispatchWorkItem?
    @ObservationIgnored private var fallbackSuggestionTask: Task<Void, Never>?

    @ObservationIgnored private var shiftMachine = ShiftStateMachine()
    @ObservationIgnored private var hostShadow: HostShadowText?
    @ObservationIgnored private var ownEditDepth: Int = 0
    @ObservationIgnored private var lastSpaceTapTime: Date?
    /// Plain `typingContext` immediately after picking a suggestion (trailing space typed or held).
    @ObservationIgnored private var suggestionSpaceBefore: String?
    @ObservationIgnored private let nowProvider: () -> Date

    public init(
        documentProxy: (any TextDocumentProxying)? = nil,
        theme: KeyboardTheme = .system,
        suggestionProvider: any TextSuggestionProviding = EmptySuggestionProvider(),
        hitZoneResolver: any KeyHitZoneResolving = StaticHitZoneResolver(),
        suggestionExecution: SuggestionWorker.Execution = .background,
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.documentProxy = documentProxy
        self.theme = theme
        self.suggestionProvider = suggestionProvider
        self.hitZoneResolver = hitZoneResolver
        self.suggestionWorker = SuggestionWorker(execution: suggestionExecution)
        self.nowProvider = nowProvider
        if documentProxy != nil {
            syncHostContext()
        }
    }

    // MARK: - Configuration & Host Sync

    public func attach(documentProxy: any TextDocumentProxying) {
        self.documentProxy = documentProxy
        hostShadow = nil
        suggestionSpaceBefore = nil
        hitZoneResolver.didResetContext()
        syncHostContext()
    }

    public func setSuggestionProvider(_ provider: any TextSuggestionProviding) {
        self.suggestionProvider = provider
        scheduleSuggestionRefresh(contextBefore: typingContext)
    }

    public func setHitZoneResolver(_ resolver: any KeyHitZoneResolving) {
        self.hitZoneResolver = resolver
        bumpHitZoneDisplayVersion()
    }

    public func warmUpHitZoneResolver() {
        hitZoneResolver.warmUp()
    }

    public func purgeHitZoneCaches() {
        hitZoneResolver.purgeCaches()
    }

    public var currentTraits: TextInputTraits {
        TextInputTraits(
            keyboardType: keyboardType,
            returnKeyType: returnKeyType,
            autocapitalizationRule: autocapitalizationRule,
            autocorrectionEnabled: autocorrectionEnabled,
            colorScheme: colorScheme,
            smartQuotesEnabled: smartQuotesEnabled,
            smartDashesEnabled: smartDashesEnabled,
            isSecureTextEntry: isSecureTextEntry,
            enablesReturnKeyAutomatically: enablesReturnKeyAutomatically
        )
    }

    /// Resolves a grid touch-down point through the active `KeyHitZoneResolving` strategy
    /// against the latest post-rollover shadow context with zero host-proxy IPC.
    public func resolveKeyHit(
        at point: CGPoint,
        in attributes: [KeyboardKeyLayoutAttributes],
        gridSize: CGSize,
        isLandscape: Bool
    ) -> KeyHitZoneResolution? {
        let contextAfter: String? = if let shadow = hostShadow {
            shadow.after
        } else {
            documentProxy?.contextAfterInput
        }
        let input = KeyHitZoneInput(
            point: point,
            attributes: attributes,
            gridSize: gridSize,
            isLandscape: isLandscape,
            plane: plane,
            shiftState: shiftState,
            traits: currentTraits,
            contextBeforeInput: typingContext,
            contextAfterInput: contextAfter,
            localeIdentifier: localeIdentifier
        )
        return hitZoneResolver.resolve(input)
    }

    public func noteKeyCommitted(_ resolution: KeyHitZoneResolution, at point: CGPoint) {
        hitZoneResolver.didCommit(resolution, at: point)
        bumpHitZoneDisplayVersion()
    }

    public func noteKeySlideRetargeted(
        from initial: KeyHitZoneResolution,
        to final: KeyboardKeyLayoutAttributes,
        at point: CGPoint
    ) {
        hitZoneResolver.didSlideRetarget(from: initial, to: final, at: point)
        bumpHitZoneDisplayVersion()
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

    public func setPlane(_ targetPlane: KeyboardPlane) {
        guard plane != targetPlane else { return }
        plane = targetPlane
        lastSpaceTapTime = nil
        hitZoneResolver.didResetContext()
        if targetPlane == .alphabetic {
            applyAutoCapitalizationIfNeeded(contextBefore: typingContext)
        }
        bumpHitZoneDisplayVersion()
    }

    /// Full host trait & context synchronization (called on field appearance or external edits).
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
        smartQuotesEnabled = traits.smartQuotesEnabled
        smartDashesEnabled = traits.smartDashesEnabled
        isSecureTextEntry = traits.isSecureTextEntry
        enablesReturnKeyAutomatically = traits.enablesReturnKeyAutomatically

        shiftMachine.clearManualUnshift()
        let context = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: context)
        scheduleSuggestionRefresh(contextBefore: context)
        bumpHitZoneDisplayVersion()
    }

    /// Handles `UIInputViewController.textDidChange(_:)`.
    /// Short-circuits async echoes of our own edits without re-polling host traits or clobbering manual un-shift.
    public func handleHostTextDidChange() {
        guard ownEditDepth == 0 else { return }
        if isOwnEditEcho {
            let alreadyRefreshed = hostShadow?.refreshedForExpected == true
            settleShadowContext()
            if !alreadyRefreshed {
                let context = typingContext
                applyAutoCapitalizationIfNeeded(contextBefore: context)
                scheduleSuggestionRefresh(contextBefore: context)
            }
            return
        }

        hostShadow = nil
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        hitZoneResolver.didResetContext()
        syncHostContext()
    }

    /// Handles `UIInputViewController.selectionDidChange(_:)`.
    /// Ignores keystroke echoes entirely; only re-syncs on genuine external cursor moves or selection changes.
    public func handleHostSelectionDidChange() {
        guard ownEditDepth == 0 else { return }
        if isOwnEditEcho {
            settleShadowContext()
            return
        }

        hostShadow = nil
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        hitZoneResolver.didResetContext()
        syncHostContext()
    }

    // MARK: - Shadow Context & Smart Space Helpers

    /// Normalized text before the cursor, using `hostShadow.expected` while a lagging host proxy catches up.
    public var typingContext: String? {
        guard let proxy = documentProxy else { return nil }
        let plainReported = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        if let shadow = hostShadow,
           shadow.isHostBehind(
               plainReported: plainReported,
               hasText: proxy.hasText,
               selectedText: proxy.selectedText,
               afterInput: proxy.contextAfterInput,
               documentID: proxy.documentIdentifier,
               now: nowProvider().timeIntervalSinceReferenceDate
           ) {
            return shadow.expected
        }
        return plainReported
    }

    /// Returns `(before, after)` around the cursor for 2D trackpad row layout.
    public func trackpadContext() -> (before: String, after: String) {
        (typingContext ?? "", documentProxy?.contextAfterInput ?? "")
    }

    private var rawLastCharacterBeforeCursor: Character? {
        guard let proxy = documentProxy else { return nil }
        let plainReported = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        if let shadow = hostShadow,
           shadow.isHostBehind(
               plainReported: plainReported,
               hasText: proxy.hasText,
               selectedText: proxy.selectedText,
               afterInput: proxy.contextAfterInput,
               documentID: proxy.documentIdentifier,
               now: nowProvider().timeIntervalSinceReferenceDate
           ) {
            return shadow.rawLast
        }
        return proxy.contextBeforeInput?.last
    }

    private var isOwnEditEcho: Bool {
        if ownEditDepth > 0 { return true }
        guard let proxy = documentProxy, let shadow = hostShadow else { return false }
        let plainReported = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        return shadow.isOwnEditEcho(
            plainReported: plainReported,
            hasText: proxy.hasText,
            selectedText: proxy.selectedText,
            afterInput: proxy.contextAfterInput,
            documentID: proxy.documentIdentifier,
            now: nowProvider().timeIntervalSinceReferenceDate
        )
    }

    private var textAfterSeparates: Bool {
        guard let first = documentProxy?.contextAfterInput.map(SmartPunctuation.plain)?.first else {
            return false
        }
        if first.isWhitespace {
            return !first.isNewline
        }
        return SmartPunctuation.closingMarks.contains(first)
    }

    /// True when a space after a finished word is held mid-sentence before existing whitespace/punctuation.
    private var spacePending: Bool {
        guard let held = suggestionSpaceBefore, held.last?.isWhitespace == false else {
            return false
        }
        return held == typingContext && textAfterSeparates
    }

    private var allowsSmartQuotes: Bool {
        smartQuotesEnabled && keyboardType.takesWords && !isSecureTextEntry
    }

    private var allowsSmartDashes: Bool {
        smartDashesEnabled && keyboardType.takesWords && !isSecureTextEntry
    }

    // MARK: - Shift Touch-Down / Touch-Up API

    /// Engages Shift immediately on touch-down (matching Apple's keyboard).
    public func beginShiftPress(preserveCapsLock: Bool = false) {
        lastSpaceTapTime = nil
        if preserveCapsLock && shiftMachine.state == .capsLock {
            return
        }
        shiftMachine.shiftDown(now: nowProvider().timeIntervalSinceReferenceDate)
        publishShiftState()
    }

    /// Releases a held Shift touch (ends chorded temporary Shift if a letter was typed while held).
    public func endShiftPress() {
        shiftMachine.shiftUp()
        publishShiftState()
    }

    /// Engages single-shot uppercase for chorded "hold Shift + tap letter" without affecting
    /// double-tap Caps Lock timing.
    public func engageTemporaryShift() {
        shiftMachine.engageTemporaryShift()
        publishShiftState()
    }

    // MARK: - Key Actions

    public func commit(_ key: KeyboardKey, overrideText: String? = nil) {
        if let overrideText {
            let text = shiftMachine.isShifted && key.isCharacterInput ? overrideText.uppercased() : overrideText
            insertCharacterText(text, action: key.action)
            return
        }

        switch key.action {
        case let .character(lower, upper):
            let text = shiftMachine.isShifted ? upper : lower
            insertCharacterText(text, action: key.action)

        case let .symbol(symbol):
            insertCharacterText(symbol, action: key.action)

        case .shift:
            // Direct tap commit API (e.g. unit tests / accessibility): touch-down + touch-up.
            beginShiftPress()
            endShiftPress()

        case .backspace:
            deleteBackward(byWord: false)

        case let .planeSwitch(targetPlane, _):
            setPlane(targetPlane)

        case .space:
            handleSpaceTap()

        case .return:
            handleReturnTap()

        case .globe:
            // Handled natively by UIInputViewController.handleInputModeList(from:with:).
            break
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
        shiftMachine.clearManualUnshift()

        // If a held mid-sentence space is pending, backspace drops the held space first (deletes 0 chars).
        if !byWord && spacePending {
            suggestionSpaceBefore = nil
            scheduleSuggestionRefresh(contextBefore: typingContext)
            return
        }
        suggestionSpaceBefore = nil

        let before = typingContext
        let count = byWord ? TextInputRules.wordDeletionLength(contextBefore: before) : 1
        rememberShadowDelete(before: before, count: count)
        withOwnEdit {
            for _ in 0..<count {
                proxy.deleteBackward()
            }
        }

        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        hitZoneResolver.didDeleteBackward(contextBefore: afterContext)
        bumpHitZoneDisplayVersion()
    }

    /// Deletes one word chunk using Option-Delete semantics for delete-key swipe-left gestures.
    /// Returns the deleted text so sliding back right can restore it live.
    @discardableResult
    public func deleteSwipeWord() -> String? {
        guard let proxy = documentProxy else { return nil }
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        shiftMachine.clearManualUnshift()

        let rawBefore = proxy.contextBeforeInput
        let context = typingContext ?? rawBefore
        guard let context,
              let count = TextInputRules.deleteSwipeWordLength(contextBefore: context) else {
            return nil
        }

        let deletedText: String
        if let rawBefore, rawBefore.count >= count {
            deletedText = String(rawBefore.suffix(count))
        } else {
            deletedText = String(context.suffix(count))
        }

        rememberShadowDelete(before: context, count: count)
        withOwnEdit {
            for _ in 0..<count {
                proxy.deleteBackward()
            }
        }

        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        hitZoneResolver.didDeleteBackward(contextBefore: afterContext)
        bumpHitZoneDisplayVersion()
        return deletedText
    }

    /// Restores a previously swipe-deleted word when dragging right during a delete-swipe gesture.
    public func restoreDeletedText(_ text: String) {
        guard let proxy = documentProxy, !text.isEmpty else { return }
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        shiftMachine.clearManualUnshift()

        let before = typingContext
        rememberShadowInsert(before: before, inserted: text)
        withOwnEdit {
            proxy.insertText(text)
        }

        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        hitZoneResolver.didResetContext()
        bumpHitZoneDisplayVersion()
    }

    public func adjustCursor(by characterOffset: Int) {
        guard characterOffset != 0 else { return }
        hostShadow = nil
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        shiftMachine.clearManualUnshift()
        documentProxy?.adjustTextPosition(byCharacterOffset: characterOffset)
        hitZoneResolver.didResetContext()
        let context = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: context)
        scheduleSuggestionRefresh(contextBefore: context)
        bumpHitZoneDisplayVersion()
    }

    public func setTrackpadActive(_ active: Bool) {
        if isTrackpadActive != active {
            isTrackpadActive = active
        }
    }

    public func selectSuggestion(_ suggestion: TextSuggestion) {
        guard let proxy = documentProxy else { return }
        lastSpaceTapTime = nil
        shiftMachine.clearManualUnshift()

        // Emit any held mid-sentence space before inserting a new suggestion.
        if spacePending {
            let beforeHeld = typingContext
            rememberShadowInsert(before: beforeHeld, inserted: " ")
            withOwnEdit {
                proxy.insertText(" ")
            }
            suggestionSpaceBefore = nil
        }

        let before = typingContext
        let prefix = TextInputRules.currentWordPrefix(contextBefore: before)
        let holdSpace = textAfterSeparates
        let baseText = allowsSmartQuotes
            ? SmartPunctuation.curled(suggestion.text, after: rawLastCharacterBeforeCursor)
            : suggestion.text
        let inserted = holdSpace ? baseText : (baseText + " ")

        let prefixRemoved = before.map { String($0.dropLast(min($0.count, prefix.count))) }
        rememberShadowInsert(before: prefixRemoved, inserted: inserted)
        withOwnEdit {
            for _ in 0..<prefix.count {
                proxy.deleteBackward()
            }
            proxy.insertText(inserted)
        }

        suggestionSpaceBefore = typingContext

        if plane != .alphabetic {
            plane = .alphabetic
        }
        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        hitZoneResolver.didResetContext()
        bumpHitZoneDisplayVersion()
    }

    public func cancelPendingSuggestions() {
        suggestionDebounceWork?.cancel()
        suggestionDebounceWork = nil
        fallbackSuggestionTask?.cancel()
        fallbackSuggestionTask = nil
        suggestionWorker.invalidate()
    }

    public func cancelPendingWork() {
        keyRepeatController.stop()
        cancelPendingSuggestions()
    }

    // MARK: - Private Helpers

    private func insertCharacterText(_ rawText: String, action: KeyboardKey.Action) {
        guard let proxy = documentProxy else { return }
        lastSpaceTapTime = nil

        // 1. Emit held mid-sentence space if the next key starts a new word instead of attaching.
        if spacePending,
           let first = rawText.first,
           !SmartPunctuation.attachesAfterWord(first) {
            let beforeHeld = typingContext
            rememberShadowInsert(before: beforeHeld, inserted: " ")
            withOwnEdit {
                proxy.insertText(" ")
            }
            suggestionSpaceBefore = nil
        }

        var before = typingContext
        var didDropSuggestionSpace = false

        // 2. Absorb trailing space from a picked suggestion when immediately followed by clause-closing punctuation.
        if rawText.count == 1,
           let ch = rawText.first,
           SmartPunctuation.clauseClosing.contains(ch),
           let afterSuggestion = suggestionSpaceBefore,
           afterSuggestion == before,
           afterSuggestion.hasSuffix(" ") {
            let trimmed = String(afterSuggestion.dropLast())
            rememberShadowDelete(before: afterSuggestion, count: 1)
            withOwnEdit {
                proxy.deleteBackward()
            }
            before = trimmed
            didDropSuggestionSpace = true
        }
        suggestionSpaceBefore = nil

        // 3. Smart em-dash (`--` -> `—`) when enabled in prose fields.
        if rawText == "-",
           allowsSmartDashes,
           let prevRaw = rawLastCharacterBeforeCursor,
           prevRaw == "-" {
            let beforeDash = before.map { String($0.dropLast()) }
            rememberShadowInsert(before: beforeDash, inserted: SmartPunctuation.emDash)
            withOwnEdit {
                proxy.deleteBackward()
                proxy.insertText(SmartPunctuation.emDash)
            }
            finishCharacterCommit(action: action)
            return
        }

        // 4. Smart quotes (`'` / `"`) when enabled in prose fields.
        let rendered: String
        if allowsSmartQuotes {
            let previousChar: Character? = didDropSuggestionSpace ? before?.last : rawLastCharacterBeforeCursor
            rendered = SmartPunctuation.curled(rawText, after: previousChar)
        } else {
            rendered = rawText
        }

        rememberShadowInsert(before: before, inserted: rendered)
        withOwnEdit {
            proxy.insertText(rendered)
        }
        finishCharacterCommit(action: action)
    }

    private func finishCharacterCommit(action: KeyboardKey.Action) {
        shiftMachine.didType()
        publishShiftState()

        if TextInputRules.shouldReturnToAlphabetic(afterCommitting: action, currentPlane: plane) {
            plane = .alphabetic
        }
        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        bumpHitZoneDisplayVersion()
    }

    private func handleSpaceTap() {
        guard let proxy = documentProxy else { return }
        let now = nowProvider()
        shiftMachine.clearManualUnshift()

        let before = typingContext

        // Swallow a redundant space tapped immediately after picking a suggestion (still counts for double-space period).
        if let afterSuggestion = suggestionSpaceBefore, afterSuggestion == before {
            if afterSuggestion.hasSuffix(" ") {
                suggestionSpaceBefore = nil
                lastSpaceTapTime = now
                if TextInputRules.shouldReturnToAlphabetic(afterCommitting: .space, currentPlane: plane) {
                    plane = .alphabetic
                }
                return
            } else if spacePending, lastSpaceTapTime == nil {
                // Mid-sentence suggestion pick already held the space; first Space tap counts toward double-space.
                lastSpaceTapTime = now
                if TextInputRules.shouldReturnToAlphabetic(afterCommitting: .space, currentPlane: plane) {
                    plane = .alphabetic
                }
                return
            }
        }

        if let lastSpace = lastSpaceTapTime,
           spacePending,
           keyboardType.takesWords,
           now.timeIntervalSince(lastSpace) <= 0.45,
           let last = before?.last,
           last.isLetter || last.isNumber || SmartPunctuation.closingWrappers.contains(last) {
            // Second quick Space while holding a mid-sentence space before existing whitespace/closing mark:
            // emit "." (plus trailing space only when text after cursor isn't already whitespace).
            let trailingIsSpace = documentProxy?.contextAfterInput?.first?.isWhitespace == true
            let inserted = trailingIsSpace ? "." : ". "
            rememberShadowInsert(before: before, inserted: inserted)
            withOwnEdit {
                proxy.insertText(inserted)
            }
            lastSpaceTapTime = nil
            suggestionSpaceBefore = nil
        } else if let lastSpace = lastSpaceTapTime,
           TextInputRules.shouldInsertPeriodForDoubleSpace(
               contextBefore: before,
               fieldType: keyboardType,
               elapsedSinceLastSpace: now.timeIntervalSince(lastSpace)
           ) {
            let prefix = before.map { String($0.dropLast()) }
            rememberShadowInsert(before: prefix, inserted: ". ")
            withOwnEdit {
                proxy.deleteBackward()
                proxy.insertText(". ")
            }
            lastSpaceTapTime = nil
            suggestionSpaceBefore = nil
        } else if !spacePending,
                  let last = before?.last,
                  !last.isWhitespace,
                  textAfterSeparates,
                  (documentProxy?.contextAfterInput?.first?.isWhitespace == true || last.isLetter || last.isNumber) {
            // Mid-sentence right before existing space/punctuation: hold the space instead of doubling it.
            suggestionSpaceBefore = before
            lastSpaceTapTime = now
        } else {
            suggestionSpaceBefore = nil
            rememberShadowInsert(before: before, inserted: " ")
            withOwnEdit {
                proxy.insertText(" ")
            }
            lastSpaceTapTime = now
        }

        if TextInputRules.shouldReturnToAlphabetic(afterCommitting: .space, currentPlane: plane) {
            plane = .alphabetic
        }
        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        bumpHitZoneDisplayVersion()
    }

    private func handleReturnTap() {
        guard let proxy = documentProxy else { return }
        if enablesReturnKeyAutomatically && !proxy.hasText && (typingContext ?? "").isEmpty {
            return
        }
        lastSpaceTapTime = nil
        suggestionSpaceBefore = nil
        shiftMachine.clearManualUnshift()

        let before = typingContext
        rememberShadowInsert(before: before, inserted: "\n")
        withOwnEdit {
            proxy.insertText("\n")
        }

        if TextInputRules.shouldReturnToAlphabetic(afterCommitting: .return, currentPlane: plane) {
            plane = .alphabetic
        }
        let afterContext = typingContext
        applyAutoCapitalizationIfNeeded(contextBefore: afterContext)
        scheduleSuggestionRefresh(contextBefore: afterContext)
        markShadowEditCompleted()
        bumpHitZoneDisplayVersion()
    }

    private func applyAutoCapitalizationIfNeeded(contextBefore: String?) {
        let shouldCap = TextInputRules.shouldAutoCapitalize(
            contextBefore: contextBefore,
            rule: autocapitalizationRule
        )
        shiftMachine.refreshAutoCapitalization(shouldCap)
        publishShiftState()
    }

    private func publishShiftState() {
        let effective = shiftMachine.effectiveState
        if shiftState != effective {
            shiftState = effective
        }
    }

    private func scheduleSuggestionRefresh(contextBefore: String?) {
        cancelPendingSuggestions()
        guard autocorrectionEnabled, keyboardType.takesWords, !isSecureTextEntry else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }

        let context = contextBefore ?? ""
        let prefix = TextInputRules.currentWordPrefix(contextBefore: context)
        // Skip 1-char prefixes (low signal and high cold-start completion cost).
        guard prefix.count >= 2 else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }

        let provider = suggestionProvider

        // Fast zero-Task path for thread-safe SyncTextSuggestionProviding implementations.
        if let syncProvider = provider as? any SyncTextSuggestionProviding {
            if suggestionWorker.execution == .immediate {
                let results = syncProvider.suggestionsSync(for: prefix, contextBefore: context)
                if suggestions != results {
                    suggestions = results
                }
                return
            }

            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.suggestionDebounceWork = nil
                    self.suggestionWorker.submit({
                        syncProvider.suggestionsSync(for: prefix, contextBefore: context)
                    }, completion: { [weak self] results in
                        guard let self else { return }
                        if self.suggestions != results {
                            self.suggestions = results
                        }
                    })
                }
            }
            suggestionDebounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            return
        }

        // Backwards-compatible fallback for arbitrary async providers.
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.suggestionDebounceWork = nil
                self.fallbackSuggestionTask = Task { [weak self] in
                    guard !Task.isCancelled else { return }
                    let results = await provider.suggestions(for: prefix, contextBefore: context)
                    guard !Task.isCancelled, let self else { return }
                    if self.suggestions != results {
                        self.suggestions = results
                    }
                }
            }
        }
        suggestionDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    // MARK: - Shadow Text Bookkeeping

    @discardableResult
    private func withOwnEdit<T>(_ body: () -> T) -> T {
        ownEditDepth += 1
        defer { ownEditDepth -= 1 }
        return body()
    }

    private func rememberShadowInsert(before: String?, inserted: String) {
        guard let proxy = documentProxy else { return }
        let plainInserted = SmartPunctuation.plain(inserted)
        let expected = (before ?? "") + plainInserted
        let rawLast: Character? = if let last = inserted.last {
            last
        } else if before == nil || before?.isEmpty == true {
            nil
        } else {
            rawLastCharacterBeforeCursor ?? before?.last
        }
        let reportedPlain = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        hostShadow = HostShadowText(
            reported: reportedPlain,
            expected: expected,
            rawLast: rawLast,
            after: proxy.contextAfterInput,
            documentID: proxy.documentIdentifier,
            until: nowProvider().timeIntervalSinceReferenceDate + HostShadowText.defaultLifetime
        )
    }

    private func rememberShadowDelete(before: String?, count: Int) {
        guard let proxy = documentProxy else { return }
        let current = before ?? ""
        let remaining = String(current.dropLast(min(current.count, max(0, count))))
        let reportedPlain = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        hostShadow = HostShadowText(
            reported: reportedPlain,
            expected: remaining,
            rawLast: remaining.last,
            after: proxy.contextAfterInput,
            documentID: proxy.documentIdentifier,
            until: nowProvider().timeIntervalSinceReferenceDate + HostShadowText.defaultLifetime
        )
    }

    private func markShadowEditCompleted() {
        guard let proxy = documentProxy, var shadow = hostShadow else { return }
        if proxy.hasText {
            shadow.sawHasText = true
        }
        let plainReported = proxy.contextBeforeInput.map(SmartPunctuation.plain) ?? ""
        if plainReported == shadow.expected {
            shadow.sawExpected = true
        }
        shadow.after = proxy.contextAfterInput
        if let docID = proxy.documentIdentifier {
            shadow.documentID = docID
        }
        shadow.refreshedForExpected = true
        hostShadow = shadow
    }

    private func settleShadowContext() {
        guard let proxy = documentProxy, var shadow = hostShadow else { return }
        let plainReported = proxy.contextBeforeInput.map(SmartPunctuation.plain)
        let behind = shadow.isHostBehind(
            plainReported: plainReported,
            hasText: proxy.hasText,
            selectedText: proxy.selectedText,
            afterInput: proxy.contextAfterInput,
            documentID: proxy.documentIdentifier,
            now: nowProvider().timeIntervalSinceReferenceDate
        )
        guard !behind else { return }
        if proxy.hasText {
            shadow.sawHasText = true
        }
        shadow.sawExpected = true
        hostShadow = shadow
    }

    private func bumpHitZoneDisplayVersion() {
        hitZoneDisplayVersion &+= 1
    }
}
