import KeyboardCore
import QuartzCore
import UIKit

/// Phase 1 suggestion provider backed by UIKit's built-in UITextChecker and UILexicon.
/// Keeps extension memory tiny while matching the TextSuggestionProviding protocol
/// so a custom spatial autocorrect engine can replace it cleanly later.
@MainActor
public final class UITextCheckerSuggestionProvider: TextSuggestionProviding {
    private let textChecker = UITextChecker()
    private let language: String
    private var lexiconEntries: [(userInput: String, documentText: String)] = []

    /// Optional diagnostics hook reporting `(durationMs, timestamp, prefix)` for each query.
    public var onQueryMeasured: ((Double, TimeInterval, String) -> Void)?

    public init(language: String = "en_US") {
        self.language = language
    }

    public func updateLexicon(_ lexicon: UILexicon) {
        lexiconEntries = lexicon.entries.map { ($0.userInput, $0.documentText) }
    }

    public func suggestions(
        for prefix: String,
        contextBefore: String
    ) async -> [TextSuggestion] {
        guard !prefix.isEmpty else { return [] }
        let signpost = KeyboardSignpost.signposter.beginInterval("TextChecker")
        let start = CACurrentMediaTime()

        var candidates: [TextSuggestion] = []
        var seen: Set<String> = []

        func appendCandidate(_ text: String, isAutocorrect: Bool = false) {
            let key = text.lowercased()
            guard !seen.contains(key), candidates.count < 3 else { return }
            seen.insert(key)
            candidates.append(TextSuggestion(text: text, isAutocorrect: isAutocorrect))
        }

        // 1. Exact Text Replacement or Contact match from UILexicon.
        let lowerPrefix = prefix.lowercased()
        for entry in lexiconEntries {
            if entry.userInput.lowercased() == lowerPrefix && entry.documentText != prefix {
                appendCandidate(entry.documentText, isAutocorrect: true)
            }
        }

        let nsPrefix = prefix as NSString
        let fullRange = NSRange(location: 0, length: nsPrefix.length)

        // 2. Check spelling; if misspelled, surface top guess as primary autocorrect candidate.
        let t0 = CACurrentMediaTime()
        let misspelled = textChecker.rangeOfMisspelledWord(
            in: prefix,
            range: fullRange,
            startingAt: 0,
            wrap: false,
            language: language
        )
        let misspelledMs = (CACurrentMediaTime() - t0) * 1000.0

        var guessesMs: Double = 0
        if misspelled.location != NSNotFound {
            let t1 = CACurrentMediaTime()
            if let guesses = textChecker.guesses(forWordRange: misspelled, in: prefix, language: language) {
                for (index, guess) in guesses.prefix(2).enumerated() {
                    appendCandidate(matchCase(of: guess, to: prefix), isAutocorrect: index == 0)
                }
            }
            guessesMs = (CACurrentMediaTime() - t1) * 1000.0
        }

        // 3. Word completions for partial prefix.
        let t2 = CACurrentMediaTime()
        if let completions = textChecker.completions(
            forPartialWordRange: fullRange,
            in: prefix,
            language: language
        ) {
            for completion in completions.prefix(3) {
                appendCandidate(matchCase(of: completion, to: prefix))
            }
        }
        let completionsMs = (CACurrentMediaTime() - t2) * 1000.0

        // 4. Prefix match from Contacts / UILexicon if slots remain.
        if candidates.count < 3 {
            for entry in lexiconEntries where entry.documentText.lowercased().hasPrefix(lowerPrefix) {
                appendCandidate(entry.documentText)
            }
        }

        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("TextChecker", signpost)
        let breakdown = String(
            format: "%@ (m=%.1f g=%.1f c=%.1f)",
            prefix,
            misspelledMs,
            guessesMs,
            completionsMs
        )
        onQueryMeasured?(durationMs, start, breakdown)

        return candidates
    }

    private func matchCase(of candidate: String, to prefix: String) -> String {
        guard let first = prefix.first, first.isUppercase else { return candidate }
        if prefix.count > 1 && prefix.allSatisfy({ !$0.isLetter || $0.isUppercase }) {
            return candidate.uppercased()
        }
        return candidate.prefix(1).uppercased() + candidate.dropFirst()
    }
}
