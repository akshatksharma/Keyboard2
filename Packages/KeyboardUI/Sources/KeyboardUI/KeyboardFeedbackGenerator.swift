import UIKit

@MainActor
public final class KeyboardFeedbackGenerator {
    public var isEnabled: Bool = true
    public var playsInputClicks: Bool = true
    public var playsHaptics: Bool = true
    public var usesCoreHaptics: Bool = true

    private var coreHapticsDriver: CoreHapticsKeyTickDriver?
    private let rigidFallbackGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private let selectionGenerator = UISelectionFeedbackGenerator()

    public init() {}

    public func prepare() {
        guard isEnabled, playsHaptics else { return }
        if usesCoreHaptics {
            activeCoreHapticsDriver().prepare()
        } else {
            rigidFallbackGenerator.prepare()
        }
        selectionGenerator.prepare()
    }

    public func tearDown() {
        coreHapticsDriver?.tearDown()
        coreHapticsDriver = nil
    }

    public func keyPressed() {
        guard isEnabled else { return }
        if playsInputClicks {
            UIDevice.current.playInputClick()
        }
        if playsHaptics {
            if usesCoreHaptics, activeCoreHapticsDriver().tickKey() {
                return
            }
            rigidFallbackGenerator.impactOccurred(intensity: 0.5)
            rigidFallbackGenerator.prepare()
        }
    }

    public func selectionChanged() {
        guard isEnabled, playsHaptics else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    public func modeActivated() {
        guard isEnabled, playsHaptics else { return }
        if usesCoreHaptics, activeCoreHapticsDriver().tickMode() {
            return
        }
        rigidFallbackGenerator.impactOccurred(intensity: 0.8)
        rigidFallbackGenerator.prepare()
    }

    private func activeCoreHapticsDriver() -> CoreHapticDriverAlias {
        if let existing = coreHapticsDriver {
            return existing
        }
        let created = CoreHapticsKeyTickDriver()
        coreHapticsDriver = created
        return created
    }

    private typealias CoreHapticDriverAlias = CoreHapticsKeyTickDriver
}
