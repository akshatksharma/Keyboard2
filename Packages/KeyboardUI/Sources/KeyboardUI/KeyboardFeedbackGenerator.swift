import UIKit

@MainActor
public final class KeyboardFeedbackGenerator {
    public var isEnabled: Bool = true
    public var playsInputClicks: Bool = true
    public var playsHaptics: Bool = true

    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let selectionGenerator = UISelectionFeedbackGenerator()

    public init() {}

    public func prepare() {
        guard isEnabled, playsHaptics else { return }
        impactGenerator.prepare()
        selectionGenerator.prepare()
    }

    public func keyPressed() {
        guard isEnabled else { return }
        if playsInputClicks {
            UIDevice.current.playInputClick()
        }
        if playsHaptics {
            impactGenerator.impactOccurred(intensity: 0.55)
            impactGenerator.prepare()
        }
    }

    public func selectionChanged() {
        guard isEnabled, playsHaptics else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    public func modeActivated() {
        guard isEnabled, playsHaptics else { return }
        impactGenerator.impactOccurred(intensity: 0.8)
        impactGenerator.prepare()
    }
}
