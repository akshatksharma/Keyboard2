import UIKit

/// Root `UIInputView` for `KeyboardViewController` adopting `UIInputViewAudioFeedback`.
///
/// UIKit only plays `UIDevice.current.playInputClick()` when the keyboard's root `UIInputView`
/// itself conforms to `UIInputViewAudioFeedback` and returns `true` for `enableInputClicksWhenVisible`;
/// conforming on a child `UIView` subview produces silent clicks in keyboard extensions.
public final class ExtensionRootInputView: UIInputView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
}
