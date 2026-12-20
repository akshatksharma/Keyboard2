import CoreGraphics
import Foundation

public enum KeyboardLayoutProvider {
    public static func layout(
        for plane: KeyboardPlane,
        keyboardType: KeyboardFieldType,
        needsGlobeKey: Bool
    ) -> [[KeyboardKey]] {
        switch plane {
        case .alphabetic:
            alphabeticRows(keyboardType: keyboardType, needsGlobeKey: needsGlobeKey)
        case .numeric:
            numericRows(keyboardType: keyboardType, needsGlobeKey: needsGlobeKey)
        case .symbolic:
            symbolicRows(keyboardType: keyboardType, needsGlobeKey: needsGlobeKey)
        }
    }

    // MARK: - Alphabetic (English QWERTY)

    private static func alphabeticRows(
        keyboardType: KeyboardFieldType,
        needsGlobeKey: Bool
    ) -> [[KeyboardKey]] {
        let row1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"].map(letterKey)
        let row2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"].map(letterKey)

        let row3: [KeyboardKey] =
            [shiftKey()] +
            ["z", "x", "c", "v", "b", "n", "m"].map(letterKey) +
            [backspaceKey()]

        let row4 = bottomRow(
            modeSwitchTarget: .numeric,
            modeSwitchLabel: "123",
            keyboardType: keyboardType,
            needsGlobeKey: needsGlobeKey
        )

        return [row1, row2, row3, row4]
    }

    // MARK: - Numeric (123)

    private static func numericRows(
        keyboardType: KeyboardFieldType,
        needsGlobeKey: Bool
    ) -> [[KeyboardKey]] {
        let row1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"].map { symbolKey($0) }
        let row2 = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""].map { symbolKey($0) }

        let row3: [KeyboardKey] =
            [planeSwitchKey(target: .symbolic, label: "#+=", width: 1.35)] +
            [".", ",", "?", "!", "'"].map { symbolKey($0, width: 1.46) } +
            [backspaceKey(width: 1.35)]

        let row4 = bottomRow(
            modeSwitchTarget: .alphabetic,
            modeSwitchLabel: "ABC",
            keyboardType: keyboardType,
            needsGlobeKey: needsGlobeKey
        )

        return [row1, row2, row3, row4]
    }

    // MARK: - Symbolic (#+=)

    private static func symbolicRows(
        keyboardType: KeyboardFieldType,
        needsGlobeKey: Bool
    ) -> [[KeyboardKey]] {
        let row1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { symbolKey($0) }
        let row2 = ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"].map { symbolKey($0) }

        let row3: [KeyboardKey] =
            [planeSwitchKey(target: .numeric, label: "123", width: 1.35)] +
            [".", ",", "?", "!", "'"].map { symbolKey($0, width: 1.46) } +
            [backspaceKey(width: 1.35)]

        let row4 = bottomRow(
            modeSwitchTarget: .alphabetic,
            modeSwitchLabel: "ABC",
            keyboardType: keyboardType,
            needsGlobeKey: needsGlobeKey
        )

        return [row1, row2, row3, row4]
    }

    // MARK: - Bottom Row

    private static func bottomRow(
        modeSwitchTarget: KeyboardPlane,
        modeSwitchLabel: String,
        keyboardType: KeyboardFieldType,
        needsGlobeKey: Bool
    ) -> [KeyboardKey] {
        var keys: [KeyboardKey] = [
            planeSwitchKey(target: modeSwitchTarget, label: modeSwitchLabel, width: needsGlobeKey ? 1.25 : 1.65)
        ]

        if needsGlobeKey {
            keys.append(
                KeyboardKey(
                    id: KeyID("globe"),
                    action: .globe,
                    role: .system,
                    width: .standard(1.25)
                )
            )
        }

        keys.append(
            KeyboardKey(
                id: KeyID("space"),
                action: .space,
                role: .space,
                width: .flexible
            )
        )

        switch keyboardType {
        case .emailAddress:
            keys.append(symbolKey("@", width: 1.15))
            keys.append(symbolKey(".", width: 1.15, variants: [".com", ".net", ".org", ".edu", ".io"]))
        case .url:
            keys.append(symbolKey(".", width: 1.15, variants: [".com", ".net", ".org", ".edu", ".io"]))
            keys.append(symbolKey("/", width: 1.15))
        case .twitter:
            keys.append(symbolKey("@", width: 1.15))
            keys.append(symbolKey("#", width: 1.15))
        default:
            break
        }

        keys.append(
            KeyboardKey(
                id: KeyID("return"),
                action: .return,
                role: .primaryAction,
                width: .standard(2.35)
            )
        )

        return keys
    }

    // MARK: - Key Builders

    private static func letterKey(_ lower: String) -> KeyboardKey {
        KeyboardKey(
            id: KeyID("letter.\(lower)"),
            action: .character(lower: lower, upper: lower.uppercased()),
            role: .character,
            width: .standard(1.0),
            variants: letterVariants[lower] ?? []
        )
    }

    private static func symbolKey(
        _ symbol: String,
        width: CGFloat = 1.0,
        variants: [String]? = nil
    ) -> KeyboardKey {
        KeyboardKey(
            id: KeyID("symbol.\(symbol)"),
            action: .symbol(symbol),
            role: .character,
            width: .standard(width),
            variants: variants ?? symbolVariants[symbol] ?? []
        )
    }

    private static func shiftKey() -> KeyboardKey {
        KeyboardKey(
            id: KeyID("shift"),
            action: .shift,
            role: .system,
            width: .standard(1.35)
        )
    }

    private static func backspaceKey(width: CGFloat = 1.35) -> KeyboardKey {
        KeyboardKey(
            id: KeyID("backspace"),
            action: .backspace,
            role: .system,
            width: .standard(width)
        )
    }

    private static func planeSwitchKey(
        target: KeyboardPlane,
        label: String,
        width: CGFloat
    ) -> KeyboardKey {
        KeyboardKey(
            id: KeyID("plane.\(target.rawValue)"),
            action: .planeSwitch(target, label: label),
            role: .system,
            width: .standard(width)
        )
    }

    // MARK: - Long-Press Variants (Diacritics & Punctuation)

    private static let letterVariants: [String: [String]] = [
        "a": ["a", "à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["c", "ç", "ć", "č"],
        "e": ["e", "è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["i", "î", "ï", "í", "ī", "į", "ì"],
        "l": ["l", "ł"],
        "n": ["n", "ñ", "ń"],
        "o": ["o", "ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["s", "ß", "ś", "š"],
        "u": ["u", "û", "ü", "ù", "ú", "ū"],
        "y": ["y", "ÿ"],
        "z": ["z", "ž", "ź", "ż"]
    ]

    private static let symbolVariants: [String: [String]] = [
        "-": ["-", "–", "—", "•"],
        "$": ["$", "€", "£", "¥", "₩", "¢"],
        "&": ["&", "§"],
        "\"": ["\"", "“", "”", "«", "»"],
        "'": ["'", "’", "‘", "`"],
        ".": [".", "…"],
        "?": ["?", "¿"],
        "!": ["!", "¡"],
        "%": ["%", "‰"],
        "=": ["=", "≈", "≠"]
    ]
}
