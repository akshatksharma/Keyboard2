import KeyboardCore
import SwiftUI
import UIKit

/// SwiftUI wrapper around KeyboardInputView so the containing app can render
/// an identical, interactive live keyboard preview for testing and theming.
public struct KeyboardInputViewRepresentable: UIViewRepresentable {
    public let controller: KeyboardController
    public let traceRecorder: TouchTraceRecorder
    public let playsHaptics: Bool
    public let playsInputClicks: Bool
    public let showsCallouts: Bool
    public let commitOnTouchDown: Bool
    public let onDictationTap: (() -> Void)?
    public let onInputViewReady: ((KeyboardInputView) -> Void)?

    public init(
        controller: KeyboardController,
        traceRecorder: TouchTraceRecorder = TouchTraceRecorder(),
        playsHaptics: Bool = true,
        playsInputClicks: Bool = true,
        showsCallouts: Bool = true,
        commitOnTouchDown: Bool = false,
        onDictationTap: (() -> Void)? = nil,
        onInputViewReady: ((KeyboardInputView) -> Void)? = nil
    ) {
        self.controller = controller
        self.traceRecorder = traceRecorder
        self.playsHaptics = playsHaptics
        self.playsInputClicks = playsInputClicks
        self.showsCallouts = showsCallouts
        self.commitOnTouchDown = commitOnTouchDown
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
        applyFlags(to: inputView)
        inputView.onDictationButtonTap = onDictationTap
        TouchWindowMonitor.shared.attach(targetView: inputView, traceRecorder: traceRecorder)
        onInputViewReady?(inputView)
        return inputView
    }

    public func updateUIView(_ uiView: KeyboardInputView, context: Context) {
        let didChange = applyFlags(to: uiView)
        uiView.onDictationButtonTap = onDictationTap
        if didChange {
            uiView.setNeedsUpdateProperties()
        }
    }

    public static func dismantleUIView(_ uiView: KeyboardInputView, coordinator: ()) {
        TouchWindowMonitor.shared.detach(targetView: uiView)
    }

    @discardableResult
    private func applyFlags(to inputView: KeyboardInputView) -> Bool {
        var changed = false
        if inputView.feedbackGenerator.playsHaptics != playsHaptics {
            inputView.feedbackGenerator.playsHaptics = playsHaptics
            changed = true
        }
        if inputView.feedbackGenerator.playsInputClicks != playsInputClicks {
            inputView.feedbackGenerator.playsInputClicks = playsInputClicks
            changed = true
        }
        if inputView.showsCallouts != showsCallouts {
            inputView.showsCallouts = showsCallouts
            changed = true
        }
        if inputView.commitOnTouchDown != commitOnTouchDown {
            inputView.commitOnTouchDown = commitOnTouchDown
            changed = true
        }
        return changed
    }
}
