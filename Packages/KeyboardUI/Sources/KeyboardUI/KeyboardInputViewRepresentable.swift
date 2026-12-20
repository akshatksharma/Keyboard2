import KeyboardCore
import SwiftUI
import UIKit

/// SwiftUI wrapper around KeyboardInputView so the containing app can render
/// an identical, interactive live keyboard preview for testing and theming.
public struct KeyboardInputViewRepresentable: UIViewRepresentable {
    public let controller: KeyboardController
    public let onDictationTap: (() -> Void)?

    public init(
        controller: KeyboardController,
        onDictationTap: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onDictationTap = onDictationTap
    }

    public func makeUIView(context: Context) -> KeyboardInputView {
        let inputView = KeyboardInputView(
            controller: controller,
            managesOwnHeight: false,
            rendersSystemBackdrop: true
        )
        inputView.onDictationButtonTap = onDictationTap
        return inputView
    }

    public func updateUIView(_ uiView: KeyboardInputView, context: Context) {
        uiView.onDictationButtonTap = onDictationTap
        uiView.setNeedsUpdateProperties()
    }
}
