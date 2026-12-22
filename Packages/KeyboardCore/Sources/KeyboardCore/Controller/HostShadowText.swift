import Foundation

/// Tracks expected document text across the keyboard's own `insertText` and `deleteBackward` calls.
///
/// iOS delivers `textDidChange` / `selectionDidChange` asynchronously after proxy mutations,
/// and WebView / Spotlight proxies can lag behind by one or more edits (even reporting `nil`
/// or `hasText == false` right after the first keystroke). `HostShadowText` distinguishes
/// our own edit echoes and lagging proxies from genuine external edits, cursor moves, and field clears.
public struct HostShadowText: Equatable, Sendable {
    public static let defaultLifetime: TimeInterval = 0.5

    /// Plain text the host reported immediately before our edit went in.
    public var reported: String?
    /// Plain text we expect `contextBeforeInput` to equal once caught up.
    public var expected: String
    /// Last raw rendered character before the cursor (preserves curly quotes for smart punctuation).
    public var rawLast: Character?
    /// Host `contextAfterInput` when our edit went in.
    public var after: String?
    /// Host `documentIdentifier` when our edit went in.
    public var documentID: UUID?
    /// Deadline past which a lagging host is no longer assumed to be catching up.
    public var until: TimeInterval
    /// Whether `hasText == true` was already observed after this edit (distinguishes a lagging
    /// empty-field proxy from a host clearing the field on Send).
    public var sawHasText: Bool
    /// Whether an async `textDidChange` already observed the caught-up `expected` text.
    public var sawExpected: Bool
    /// Whether we already ran auto-caps and suggestion scheduling for `expected`.
    public var refreshedForExpected: Bool

    public init(
        reported: String?,
        expected: String,
        rawLast: Character?,
        after: String?,
        documentID: UUID?,
        until: TimeInterval,
        sawHasText: Bool = false,
        sawExpected: Bool = false,
        refreshedForExpected: Bool = false
    ) {
        self.reported = reported
        self.expected = expected
        self.rawLast = rawLast
        self.after = after
        self.documentID = documentID
        self.until = until
        self.sawHasText = sawHasText
        self.sawExpected = sawExpected
        self.refreshedForExpected = refreshedForExpected
    }

    /// Returns true if the host proxy is still behind our most recent edit.
    public func isHostBehind(
        plainReported: String?,
        hasText: Bool,
        selectedText: String?,
        afterInput: String?,
        documentID currentDocID: UUID?,
        now: TimeInterval
    ) -> Bool {
        guard !sawExpected,
              now <= until,
              (selectedText ?? "").isEmpty,
              afterInput == after,
              documentID == nil || currentDocID == nil || currentDocID == documentID
        else {
            return false
        }

        if !hasText {
            guard !sawHasText, reported == nil, !expected.isEmpty else {
                return false
            }
        }

        guard let plainReported else {
            return !expected.isEmpty
        }
        if plainReported == expected {
            return false
        }
        if plainReported == reported {
            return true
        }

        let baseCount = reported?.count ?? 0
        if expected.count >= baseCount {
            return plainReported.count >= baseCount && expected.hasPrefix(plainReported)
        } else {
            return plainReported.count <= baseCount
                && (reported?.hasPrefix(plainReported) ?? false)
                && plainReported.hasPrefix(expected)
        }
    }

    /// Returns true if a host `textDidChange` / `selectionDidChange` callback is echoing
    /// (or catching up to) our own recent edit rather than an external edit or cursor move.
    public func isOwnEditEcho(
        plainReported: String?,
        hasText: Bool,
        selectedText: String?,
        afterInput: String?,
        documentID currentDocID: UUID?,
        now: TimeInterval
    ) -> Bool {
        guard (selectedText ?? "").isEmpty,
              afterInput == after,
              documentID == nil || currentDocID == nil || currentDocID == documentID
        else {
            return false
        }

        if isHostBehind(
            plainReported: plainReported,
            hasText: hasText,
            selectedText: selectedText,
            afterInput: afterInput,
            documentID: currentDocID,
            now: now
        ) {
            return true
        }

        guard now <= until || sawExpected else {
            return false
        }

        if expected.isEmpty {
            return !hasText || (plainReported ?? "").isEmpty
        }

        guard hasText else { return false }
        return (plainReported ?? "") == expected
    }
}
