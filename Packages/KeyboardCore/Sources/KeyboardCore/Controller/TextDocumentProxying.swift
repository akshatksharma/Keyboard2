import Foundation

@MainActor
public protocol TextDocumentProxying: AnyObject {
    var contextBeforeInput: String? { get }
    var contextAfterInput: String? { get }
    var selectedText: String? { get }
    var hasText: Bool { get }
    var documentIdentifier: UUID? { get }
    var traits: TextInputTraits { get }

    func insertText(_ text: String)
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
}

public extension TextDocumentProxying {
    var hasText: Bool {
        !(contextBeforeInput?.isEmpty ?? true)
            || !(contextAfterInput?.isEmpty ?? true)
            || !(selectedText?.isEmpty ?? true)
    }

    var documentIdentifier: UUID? { nil }
}

/// In-memory text document proxy used for unit tests and in-app live previews.
@MainActor
public final class MockTextDocumentProxy: TextDocumentProxying {
    public var beforeCursor: String
    public var afterCursor: String
    public var selectedText: String?
    public var documentIdentifier: UUID?
    public var traits: TextInputTraits
    public var onChange: ((String) -> Void)?

    public init(
        beforeCursor: String = "",
        afterCursor: String = "",
        selectedText: String? = nil,
        documentIdentifier: UUID? = nil,
        traits: TextInputTraits = .default
    ) {
        self.beforeCursor = beforeCursor
        self.afterCursor = afterCursor
        self.selectedText = selectedText
        self.documentIdentifier = documentIdentifier
        self.traits = traits
    }

    public var fullText: String {
        beforeCursor + (selectedText ?? "") + afterCursor
    }

    public var hasText: Bool {
        !beforeCursor.isEmpty || !afterCursor.isEmpty || !(selectedText?.isEmpty ?? true)
    }

    public var contextBeforeInput: String? {
        beforeCursor.isEmpty ? nil : beforeCursor
    }

    public var contextAfterInput: String? {
        afterCursor.isEmpty ? nil : afterCursor
    }

    public func insertText(_ text: String) {
        selectedText = nil
        beforeCursor.append(text)
        onChange?(fullText)
    }

    public func deleteBackward() {
        if selectedText != nil {
            selectedText = nil
        } else if !beforeCursor.isEmpty {
            beforeCursor.removeLast()
        }
        onChange?(fullText)
    }

    public func adjustTextPosition(byCharacterOffset offset: Int) {
        selectedText = nil
        if offset < 0 {
            let count = min(-offset, beforeCursor.count)
            guard count > 0 else { return }
            let splitIndex = beforeCursor.index(beforeCursor.endIndex, offsetBy: -count)
            let moved = String(beforeCursor[splitIndex...])
            beforeCursor.removeSubrange(splitIndex...)
            afterCursor = moved + afterCursor
        } else if offset > 0 {
            let count = min(offset, afterCursor.count)
            guard count > 0 else { return }
            let splitIndex = afterCursor.index(afterCursor.startIndex, offsetBy: count)
            let moved = String(afterCursor[..<splitIndex])
            afterCursor.removeSubrange(..<splitIndex)
            beforeCursor.append(moved)
        }
    }
}
