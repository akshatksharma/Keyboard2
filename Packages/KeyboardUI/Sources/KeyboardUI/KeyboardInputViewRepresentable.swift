import KeyboardCore
import SwiftUI
import UIKit

/// SwiftUI wrapper around KeyboardInputView so the containing app can render
/// an identical, interactive live keyboard preview for testing and theming.
public struct KeyboardInputViewRepresentable: UIViewRepresentable {
    public let controller: KeyboardController
    public let showsHitZoneOverlay: Bool
    public let onDictationTap: (() -> Void)?

    public init(
        controller: KeyboardController,
        showsHitZoneOverlay: Bool = false,
        onDictationTap: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.showsHitZoneOverlay = showsHitZoneOverlay
        self.onDictationTap = onDictationTap
    }

    public func makeUIView(context: Context) -> KeyboardInputView {
        let inputView = KeyboardInputView(
            controller: controller,
            managesOwnHeight: false,
            rendersSystemBackdrop: true
        )
        inputView.showsHitZoneOverlay = showsHitZoneOverlay
        inputView.onDictationButtonTap = onDictationTap
        return inputView
    }

    public func updateUIView(_ uiView: KeyboardInputView, context: Context) {
        uiView.showsHitZoneOverlay = showsHitZoneOverlay
        uiView.onDictationButtonTap = onDictationTap
    }
}
