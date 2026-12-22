import Foundation

/// Smart quotes, smart dashes, and clause-closing punctuation rules matching Apple's iOS keyboard.
public enum SmartPunctuation {
    public static let openDoubleQuote = "\u{201C}"
    public static let closeDoubleQuote = "\u{201D}"
    public static let openSingleQuote = "\u{2018}"
    public static let closeSingleQuote = "\u{2019}"
    public static let apostrophe = "\u{2019}"
    public static let emDash = "\u{2014}"

    /// Punctuation marks that attach directly to a preceding word (absorbing a suggestion's trailing space).
    public static let clauseClosing: Set<Character> = [",", ".", "!", "?", ";", ":", ")"]
    /// Marks after the cursor that already separate a preceding word (no duplicate space needed).
    public static let closingMarks: Set<Character> = [",", ".", "!", "?", ";", ":", ")", "]", "}", "\"", "'", "\u{201D}", "\u{2019}", "\u{2026}"]
    /// Closing wrappers that a sentence-ending punctuation mark or double-space period may follow.
    public static let closingWrappers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", ")", "]", "}"]

    /// Normalizes curly quotes to straight quotes 1:1 so character counts and word boundaries stay aligned.
    public static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x2018...0x201E).contains($0.value) }) else {
            return text
        }
        return String(text.map { character -> Character in
            switch character {
            case "\u{2018}", "\u{2019}", "\u{201A}": "'"
            case "\u{201C}", "\u{201D}", "\u{201E}": "\""
            default: character
            }
        })
    }

    /// True if a quote placed after `previous` should be an opening quote.
    public static func opensQuote(after previous: Character?) -> Bool {
        guard let previous else { return true }
        return previous.isWhitespace
            || previous.isNewline
            || "([{".contains(previous)
            || previous == openDoubleQuote.first
            || previous == openSingleQuote.first
    }

    /// Curls straight single/double quotes in `text` given the raw character immediately before the cursor.
    public static func curled(_ text: String, after previous: Character?) -> String {
        guard text.contains(where: { $0 == "'" || $0 == "\"" }) else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var last = previous
        let chars = Array(text)

        for (index, ch) in chars.enumerated() {
            let piece: String
            switch ch {
            case "'":
                let next = (index + 1 < chars.count) ? chars[index + 1] : nil
                if chars.count > 1, last?.isLetter == true, next?.isLetter == true {
                    piece = apostrophe
                } else {
                    piece = opensQuote(after: last) ? openSingleQuote : closeSingleQuote
                }
            case "\"":
                piece = opensQuote(after: last) ? openDoubleQuote : closeDoubleQuote
            default:
                piece = String(ch)
            }
            output.append(piece)
            last = piece.last
        }
        return output
    }

    /// True when typing `character` should attach directly after a finished word without emitting a pending space.
    public static func attachesAfterWord(_ character: Character) -> Bool {
        clauseClosing.contains(character)
            || character == "]"
            || character == "}"
            || character == "'"
            || character == "\u{2019}"
            || character == "\u{201D}"
            || character == "-"
            || character == "/"
    }
}
