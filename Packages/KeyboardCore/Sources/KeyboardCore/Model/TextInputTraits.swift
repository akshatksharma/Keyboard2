import Foundation

public enum KeyboardFieldType: String, Sendable, Equatable {
    case `default`
    case emailAddress
    case url
    case webSearch
    case numberPad
    case decimalPad
    case twitter

    /// True for prose/search fields where smart punctuation, double-space period, and suggestions apply.
    public var takesWords: Bool {
        switch self {
        case .default, .webSearch, .twitter:
            true
        case .emailAddress, .url, .numberPad, .decimalPad:
            false
        }
    }
}

public enum ReturnKeyKind: String, Sendable, Equatable {
    case `return`
    case go
    case google
    case join
    case next
    case route
    case search
    case send
    case yahoo
    case done
    case `continue`

    public var displayTitle: String {
        switch self {
        case .return: "return"
        case .go: "go"
        case .google: "search"
        case .join: "join"
        case .next: "next"
        case .route: "route"
        case .search: "search"
        case .send: "send"
        case .yahoo: "search"
        case .done: "done"
        case .continue: "continue"
        }
    }

    public var isProminent: Bool {
        switch self {
        case .go, .google, .join, .route, .search, .send, .yahoo, .done, .continue:
            true
        case .return, .next:
            false
        }
    }
}

public enum AutocapitalizationRule: String, Sendable, Equatable {
    case none
    case words
    case sentences
    case allCharacters
}

public enum KeyboardColorScheme: String, Sendable, Equatable {
    case light
    case dark
}

public struct TextInputTraits: Sendable, Equatable {
    public var keyboardType: KeyboardFieldType
    public var returnKeyType: ReturnKeyKind
    public var autocapitalizationRule: AutocapitalizationRule
    public var autocorrectionEnabled: Bool
    public var colorScheme: KeyboardColorScheme
    public var smartQuotesEnabled: Bool
    public var smartDashesEnabled: Bool
    public var isSecureTextEntry: Bool
    public var enablesReturnKeyAutomatically: Bool

    public init(
        keyboardType: KeyboardFieldType = .default,
        returnKeyType: ReturnKeyKind = .return,
        autocapitalizationRule: AutocapitalizationRule = .sentences,
        autocorrectionEnabled: Bool = true,
        colorScheme: KeyboardColorScheme = .light,
        smartQuotesEnabled: Bool = true,
        smartDashesEnabled: Bool = true,
        isSecureTextEntry: Bool = false,
        enablesReturnKeyAutomatically: Bool = false
    ) {
        self.keyboardType = keyboardType
        self.returnKeyType = returnKeyType
        self.autocapitalizationRule = autocapitalizationRule
        self.autocorrectionEnabled = autocorrectionEnabled
        self.colorScheme = colorScheme
        self.smartQuotesEnabled = smartQuotesEnabled
        self.smartDashesEnabled = smartDashesEnabled
        self.isSecureTextEntry = isSecureTextEntry
        self.enablesReturnKeyAutomatically = enablesReturnKeyAutomatically
    }

    public static let `default` = TextInputTraits()
}
