import KeyboardCore
import SwiftUI
import UIKit

/// SwiftUI wrapper around KeyboardInputView so the containing app can render
/// an identical, interactive live keyboard preview for testing and theming.
public struct KeyboardInputViewRepresentable: UIViewRepresentable {
    public let controller: KeyboardController
    public let traceRecorder: TouchTraceRecorder
    public let onDictationTap: (() -> Void)?
    public let onInputViewReady: ((KeyboardInputView) -> Void)?

    public init(
        controller: KeyboardController,
        traceRecorder: TouchTraceRecorder = TouchTraceRecorder(),
        onDictationTap: (() -> Void)? = nil,
        onInputViewReady: ((KeyboardInputView) -> Void)? = nil
    ) {
        self.controller = controller
        self.traceRecorder = traceRecorder
        self.onDictationTap = onDictationTap
        self.onInputViewReady = onInputViewReady
    }

    public func makeUIView(context: Context) -> KeyboardInputView {
        let inputView = KeyboardInputView(
            controller: controller,
            traceRecorder: traceRecorder,
            managesOwnHeight: false,
            rendersSystemBackdrop: true
        )
        inputView.onDictationButtonTap = onDictationTap
        onInputViewReady?(inputView)
        return inputView
    }

    public func updateUIView(_ uiView: KeyboardInputView, context: Context) {
        uiView.onDictationButtonTap = onDictationTap
        uiView.setNeedsUpdateProperties()
    }
}
