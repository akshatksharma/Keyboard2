import KeyboardCore
import QuartzCore
import UIKit

/// Phase 1 suggestion provider backed by UIKit's built-in `UITextChecker` and `UILexicon`.
///
/// Optimized for low-latency typing:
/// - Lazily initializes `UITextChecker` via post-first-frame `warmUp()` so cold keyboard open stays fast.
/// - Caches both spelling validity and per-prefix results (up to 2,048 entries) so repeated/backspaced prefixes
///   return in < 0.01 ms with zero `UITextChecker` calls.
/// - Uses O(1) dictionary lookup for exact `UILexicon` text-replacement shortcuts.
/// - Skips expensive `completions(forPartialWordRange:)` on 2-character or misspelled prefixes and whenever
///   3 slots are already filled.
@MainActor
public final class UITextCheckerSuggestionProvider: TextSuggestionProviding {
    private static let maxCacheEntries = 2_048

    private var textChecker: UITextChecker?
    private let language: String
    private var exactShortcuts: [String: String] = [:]
    private var lexiconTerms: [(lower: String, documentText: String)] = []
    private var suggestionCache: [String: [TextSuggestion]] = [:]
    private var validityCache: [String: Bool] = [:]

    /// Optional diagnostics hook reporting `(durationMs, timestamp, prefix)` for each query.
    public var onQueryMeasured: ((Double, TimeInterval, String) -> Void)?

    public init(language: String = "en_US") {
        self.language = language
    }

    /// Warms `UITextChecker` after the keyboard's first frame commits so cold appearance never stalls.
    public func warmUp() {
        guard textChecker == nil else { return }
        let instance = UITextChecker()
        _ = instance.rangeOfMisspelledWord(
            in: "hello",
            range: NSRange(location: 0, length: 5),
            startingAt: 0,
            wrap: false,
            language: language
        )
        textChecker = instance
    }

    public func updateLexicon(_ lexicon: UILexicon) {
        var shortcuts: [String: String] = [:]
        var terms: [(lower: String, documentText: String)] = []
        terms.reserveCapacity(lexicon.entries.count)

        for entry in lexicon.entries {
            let input = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let output = entry.documentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty, !output.isEmpty else { continue }
            let lowerInput = input.lowercased()
            if lowerInput != output.lowercased() {
                shortcuts[lowerInput] = output
            } else {
                terms.append((output.lowercased(), output))
            }
        }

        exactShortcuts = shortcuts
        lexiconTerms = terms
        suggestionCache.removeAll(keepingCapacity: true)
    }

    public func clearCaches() {
        suggestionCache.removeAll(keepingCapacity: true)
        validityCache.removeAll(keepingCapacity: true)
    }

    private var activeChecker: UITextChecker {
        if let textChecker {
            return textChecker
        }
        let created = UITextChecker()
        textChecker = created
        return created
    }

    public func suggestions(
        for prefix: String,
        contextBefore: String
    ) async -> [TextSuggestion] {
        guard !prefix.isEmpty else { return [] }

        if let cached = suggestionCache[prefix] {
            return cached
        }

        let signpost = KeyboardSignpost.signposter.beginInterval("TextChecker")
        let start = CACurrentMediaTime()

        var candidates: [TextSuggestion] = []
        candidates.reserveCapacity(3)
        var seen: Set<String> = []

        func appendCandidate(_ text: String, isAutocorrect: Bool = false) {
            let key = text.lowercased()
            guard !seen.contains(key), candidates.count < 3 else { return }
            seen.insert(key)
            candidates.append(TextSuggestion(text: text, isAutocorrect: isAutocorrect))
        }

        // 1. O(1) exact Text Replacement match from UILexicon.
        let lowerPrefix = prefix.lowercased()
        if let replacement = exactShortcuts[lowerPrefix], replacement != prefix {
            appendCandidate(replacement, isAutocorrect: true)
        }

        let checker = activeChecker
        let nsPrefix = prefix as NSString
        let fullRange = NSRange(location: 0, length: nsPrefix.length)

        // 2. Check spelling (cached) and fetch top guesses when misspelled.
        let t0 = CACurrentMediaTime()
        let isValid: Bool
        if let cachedValid = validityCache[prefix] {
            isValid = cachedValid
        } else {
            let misspelled = checker.rangeOfMisspelledWord(
                in: prefix,
                range: fullRange,
                startingAt: 0,
                wrap: false,
                language: language
            )
            isValid = (misspelled.location == NSNotFound)
            if validityCache.count >= Self.maxCacheEntries {
                validityCache.removeAll(keepingCapacity: true)
            }
            validityCache[prefix] = isValid
        }
        let misspelledMs = (CACurrentMediaTime() - t0) * 1000.0

        var guessesMs: Double = 0
        if !isValid && candidates.count < 3 {
            let t1 = CACurrentMediaTime()
            if let guesses = checker.guesses(forWordRange: fullRange, in: prefix, language: language) {
                for (index, guess) in guesses.prefix(2).enumerated() {
                    appendCandidate(matchCase(of: guess, to: prefix), isAutocorrect: index == 0)
                }
            }
            guessesMs = (CACurrentMediaTime() - t1) * 1000.0
        }

        // 3. Word completions only for valid prefixes of 3+ chars when slots remain.
        // Skipping 2-char and misspelled completions eliminates the 20-60ms UITextChecker stalls.
        var completionsMs: Double = 0
        if isValid && prefix.count >= 3 && candidates.count < 3 {
            let t2 = CACurrentMediaTime()
            if let completions = checker.completions(
                forPartialWordRange: fullRange,
                in: prefix,
                language: language
            ) {
                for completion in completions.prefix(3) {
                    appendCandidate(matchCase(of: completion, to: prefix))
                }
            }
            completionsMs = (CACurrentMediaTime() - t2) * 1000.0
        }

        // 4. Prefix match from Contacts / UILexicon if slots remain.
        if candidates.count < 3 && !lexiconTerms.isEmpty {
            for entry in lexiconTerms where entry.lower.hasPrefix(lowerPrefix) {
                appendCandidate(entry.documentText)
                if candidates.count >= 3 { break }
            }
        }

        if suggestionCache.count >= Self.maxCacheEntries {
            suggestionCache.removeAll(keepingCapacity: true)
        }
        suggestionCache[prefix] = candidates

        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        KeyboardSignpost.signposter.endInterval("TextChecker", signpost)
        if let onQueryMeasured {
            let breakdown = String(
                format: "%@ (m=%.1f g=%.1f c=%.1f)",
                prefix,
                misspelledMs,
                guessesMs,
                completionsMs
            )
            onQueryMeasured(durationMs, start, breakdown)
        }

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
