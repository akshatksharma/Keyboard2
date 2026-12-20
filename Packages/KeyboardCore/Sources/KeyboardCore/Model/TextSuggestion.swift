import Foundation

public struct TextSuggestion: Equatable, Identifiable, Sendable {
    public let id: String
    public let text: String
    public let isAutocorrect: Bool

    public init(text: String, isAutocorrect: Bool = false) {
        self.id = "\(text)-\(isAutocorrect)"
        self.text = text
        self.isAutocorrect = isAutocorrect
    }
}

public protocol TextSuggestionProviding: Sendable {
    func suggestions(
        for prefix: String,
        contextBefore: String
    ) async -> [TextSuggestion]
}

public struct EmptySuggestionProvider: TextSuggestionProviding {
    public init() {}

    public func suggestions(
        for prefix: String,
        contextBefore: String
    ) async -> [TextSuggestion] {
        []
    }
}
