import Foundation

public enum TextInputRules {
    /// Determines whether the keyboard should auto-shift based on preceding text and host field rules.
    public static func shouldAutoCapitalize(
        contextBefore: String?,
        rule: AutocapitalizationRule
    ) -> Bool {
        switch rule {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            guard let contextBefore, !contextBefore.isEmpty else { return true }
            return contextBefore.last?.isWhitespace == true || contextBefore.last?.isNewline == true
        case .sentences:
            guard let contextBefore, !contextBefore.isEmpty else { return true }
            if contextBefore.last?.isNewline == true {
                return true
            }
            // Trim trailing spaces; if nothing left, we are at start of line/document.
            let trimmed = contextBefore.reversed().drop(while: { $0 == " " || $0 == "\t" })
            guard let firstNonSpace = trimmed.first else {
                return true
            }
            // Only capitalize after sentence-ending punctuation followed by at least one space.
            guard contextBefore.last == " " || contextBefore.last == "\t" else {
                return false
            }
            // Skip closing quotes/brackets immediately following punctuation, e.g. `Hello!" `
            let closingWrappers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}"]
            let effectiveChar = trimmed.first(where: { !closingWrappers.contains($0) }) ?? firstNonSpace
            return effectiveChar == "." || effectiveChar == "?" || effectiveChar == "!"
        }
    }

    /// Determines whether tapping Space should convert the trailing space into `". "`.
    public static func shouldInsertPeriodForDoubleSpace(
        contextBefore: String?,
        fieldType: KeyboardFieldType,
        elapsedSinceLastSpace: TimeInterval,
        threshold: TimeInterval = 0.45
    ) -> Bool {
        guard elapsedSinceLastSpace <= threshold else { return false }
        guard fieldType.takesWords else { return false }
        guard let contextBefore, contextBefore.count >= 2 else { return false }
        guard contextBefore.hasSuffix(" ") else { return false }

        let beforeSpaceIndex = contextBefore.index(before: contextBefore.endIndex)
        let charBeforeSpace = contextBefore[contextBefore.index(before: beforeSpaceIndex)]
        return charBeforeSpace.isLetter
            || charBeforeSpace.isNumber
            || SmartPunctuation.closingWrappers.contains(charBeforeSpace)
    }

    /// Computes how many characters to delete to remove the trailing word (plus any trailing spaces).
    public static func wordDeletionLength(contextBefore: String?) -> Int {
        guard let contextBefore, !contextBefore.isEmpty else { return 1 }

        var count = 0
        var index = contextBefore.endIndex

        // First consume any trailing spaces (stop at newline).
        while index > contextBefore.startIndex {
            let prev = contextBefore.index(before: index)
            let char = contextBefore[prev]
            if char == " " || char == "\t" {
                count += 1
                index = prev
            } else {
                break
            }
        }

        // If the immediately preceding character is a newline, delete just one step.
        if count == 0, index > contextBefore.startIndex {
            let prev = contextBefore.index(before: index)
            if contextBefore[prev].isNewline {
                return 1
            }
        }

        // Consume non-whitespace characters forming the preceding word.
        while index > contextBefore.startIndex {
            let prev = contextBefore.index(before: index)
            let char = contextBefore[prev]
            if char.isWhitespace || char.isNewline {
                break
            }
            count += 1
            index = prev
        }

        return max(1, count)
    }

    /// Computes Option-Delete word-swipe deletion length: consumes trailing spaces/punctuation
    /// together with the preceding word token (e.g. `"Hello, world. "` -> `"world. "`).
    /// Returns nil when nothing exists before the cursor.
    public static func deleteSwipeWordLength(contextBefore: String?) -> Int? {
        guard let contextBefore, !contextBefore.isEmpty else { return nil }

        var count = 0
        var index = contextBefore.endIndex

        while index > contextBefore.startIndex {
            let prev = contextBefore.index(before: index)
            if !isDeleteSwipeWordChar(contextBefore[prev]) {
                index = prev
                count += 1
            } else {
                break
            }
        }
        while index > contextBefore.startIndex {
            let prev = contextBefore.index(before: index)
            if isDeleteSwipeWordChar(contextBefore[prev]) {
                index = prev
                count += 1
            } else {
                break
            }
        }

        return count > 0 ? count : nil
    }

    private static func isDeleteSwipeWordChar(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber || character == "_" {
            return true
        }
        if character == "'" || character == "\u{2019}" {
            return true
        }
        return character.unicodeScalars.first?.properties.isEmojiPresentation == true
    }

    /// Extracts the current word fragment immediately before the cursor for autocomplete.
    public static func currentWordPrefix(contextBefore: String?) -> String {
        guard let contextBefore, !contextBefore.isEmpty else { return "" }
        guard let last = contextBefore.last, !last.isWhitespace, !last.isNewline else {
            return ""
        }

        var start = contextBefore.endIndex
        while start > contextBefore.startIndex {
            let prev = contextBefore.index(before: start)
            let char = contextBefore[prev]
            if char.isLetter || char == "'" || char == "\u{2019}" || char == "-" {
                start = prev
            } else {
                break
            }
        }
        return String(contextBefore[start...])
    }

    /// Matches iOS behavior: pressing Space, Return, or apostrophe from numeric/symbolic planes returns to alphabetic.
    public static func shouldReturnToAlphabetic(
        afterCommitting action: KeyboardKey.Action,
        currentPlane: KeyboardPlane
    ) -> Bool {
        guard currentPlane != .alphabetic else { return false }
        switch action {
        case .space, .return:
            return true
        case let .symbol(value):
            return value == "'" || value == "\u{2019}"
        default:
            return false
        }
    }
}
