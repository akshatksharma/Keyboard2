import KeyboardCore
import UIKit

/// Bridges UIInputViewController.textDocumentProxy to KeyboardCore's TextDocumentProxying protocol.
/// Always resolves the live proxy via the view controller to avoid stale references across field changes.
@MainActor
final class UITextDocumentProxyAdapter: TextDocumentProxying {
    private weak var viewController: UIInputViewController?

    init(viewController: UIInputViewController) {
        self.viewController = viewController
    }

    private var proxy: UITextDocumentProxy? {
        viewController?.textDocumentProxy
    }

    var contextBeforeInput: String? {
        proxy?.documentContextBeforeInput
    }

    var contextAfterInput: String? {
        proxy?.documentContextAfterInput
    }

    var selectedText: String? {
        proxy?.selectedText
    }

    var traits: TextInputTraits {
        guard let proxy else { return .default }

        let fallbackScheme: KeyboardColorScheme =
            (viewController?.traitCollection.userInterfaceStyle == .dark) ? .dark : .light

        let colorScheme: KeyboardColorScheme = switch proxy.keyboardAppearance ?? .default {
        case .dark: .dark
        case .light: .light
        case .default: fallbackScheme
        @unknown default: fallbackScheme
        }

        return TextInputTraits(
            keyboardType: mapKeyboardType(proxy.keyboardType ?? .default),
            returnKeyType: mapReturnKeyType(proxy.returnKeyType ?? .default),
            autocapitalizationRule: mapAutocapitalization(proxy.autocapitalizationType ?? .sentences),
            autocorrectionEnabled: (proxy.autocorrectionType ?? .default) != .no,
            colorScheme: colorScheme
        )
    }

    func insertText(_ text: String) {
        proxy?.insertText(text)
    }

    func deleteBackward() {
        proxy?.deleteBackward()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        proxy?.adjustTextPosition(byCharacterOffset: offset)
    }

    // MARK: - Trait Mapping

    private func mapKeyboardType(_ type: UIKeyboardType) -> KeyboardFieldType {
        switch type {
        case .emailAddress: .emailAddress
        case .URL: .url
        case .webSearch: .webSearch
        case .numberPad: .numberPad
        case .decimalPad: .decimalPad
        case .twitter: .twitter
        default: .default
        }
    }

    private func mapReturnKeyType(_ type: UIReturnKeyType) -> ReturnKeyKind {
        switch type {
        case .go: .go
        case .google: .google
        case .join: .join
        case .next: .next
        case .route: .route
        case .search: .search
        case .send: .send
        case .yahoo: .yahoo
        case .done: .done
        case .continue: .continue
        default: .return
        }
    }

    private func mapAutocapitalization(_ type: UITextAutocapitalizationType) -> AutocapitalizationRule {
        switch type {
        case .none: .none
        case .words: .words
        case .sentences: .sentences
        case .allCharacters: .allCharacters
        @unknown default: .sentences
        }
    }
}
