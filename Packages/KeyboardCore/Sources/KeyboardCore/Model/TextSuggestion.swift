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

/// Synchronous, thread-safe suggestion provider that `KeyboardController` runs off the main thread
/// via `SuggestionWorker` without spawning per-keystroke Swift Tasks or blocking UI updates.
public protocol SyncTextSuggestionProviding: TextSuggestionProviding {
    func suggestionsSync(
        for prefix: String,
        contextBefore: String
    ) -> [TextSuggestion]
}

public extension SyncTextSuggestionProviding {
    func suggestions(
        for prefix: String,
        contextBefore: String
    ) async -> [TextSuggestion] {
        suggestionsSync(for: prefix, contextBefore: contextBefore)
    }
}

public struct EmptySuggestionProvider: SyncTextSuggestionProviding {
    public init() {}

    public func suggestionsSync(
        for prefix: String,
        contextBefore: String
    ) -> [TextSuggestion] {
        []
    }
}
