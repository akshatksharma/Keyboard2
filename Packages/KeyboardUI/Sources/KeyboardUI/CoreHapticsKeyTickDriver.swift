import CoreHaptics
import Foundation

/// Low-latency key-tap haptic driver backed directly by Core Haptics (`CHHapticEngine`).
///
/// Prebuilds a crisp transient `CHHapticPatternPlayer` with `playsHapticsOnly = true`
/// (avoiding audio-graph overhead and key-click interference) and `isAutoShutdownEnabled = true`
/// (powering down automatically when idle). Handles engine stops/resets gracefully with a
/// failure cooldown so haptic server interruptions never stall typing.
@MainActor
final class CoreHapticsKeyTickDriver {
    private static let keyIntensity: Float = 0.45
    private static let keySharpness: Float = 0.85
    private static let modeIntensity: Float = 0.78
    private static let modeSharpness: Float = 0.72
    private static let failureCooldown: TimeInterval = 0.5

    private let supportsHaptics: Bool
    private var engine: CHHapticEngine?
    private var keyPlayer: CHHapticPatternPlayer?
    private var modePlayer: CHHapticPatternPlayer?
    private var needsStart = true
    private var needsRebuild = false
    private var lastFailureAt: TimeInterval = -.infinity

    init(supportsHaptics: Bool = CHHapticEngine.capabilitiesForHardware().supportsHaptics) {
        self.supportsHaptics = supportsHaptics
    }

    /// Warms up the engine asynchronously when the keyboard appears without blocking the first frame.
    func prepare() {
        guard ensureReady(), needsStart, let engine else { return }
        needsStart = false
        engine.start { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.needsStart = true
                }
            }
        }
    }

    /// Plays the prebuilt transient key tap. Returns `false` if unavailable so caller can fall back to UIKit.
    @discardableResult
    func tickKey() -> Bool {
        play(isModeActivation: false)
    }

    /// Plays a firmer transient pulse when activating long-press variants or trackpad mode.
    @discardableResult
    func tickMode() -> Bool {
        play(isModeActivation: true)
    }

    /// Stops the engine and releases players when the keyboard disappears or receives a memory warning.
    func tearDown() {
        keyPlayer = nil
        modePlayer = nil
        engine?.stop(completionHandler: nil)
        engine = nil
        needsStart = true
        needsRebuild = false
    }

    private func play(isModeActivation: Bool) -> Bool {
        guard supportsHaptics else { return false }
        if playIfReady(isModeActivation: isModeActivation) {
            return true
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFailureAt >= Self.failureCooldown else {
            return false
        }

        tearDown()
        if !playIfReady(isModeActivation: isModeActivation) {
            lastFailureAt = now
            tearDown()
            return false
        }
        return true
    }

    private func playIfReady(isModeActivation: Bool) -> Bool {
        guard ensureReady(), let engine else { return false }
        if needsStart {
            do {
                try engine.start()
                needsStart = false
            } catch {
                needsStart = true
                return false
            }
        }
        guard let player = isModeActivation ? modePlayer : keyPlayer else {
            return false
        }
        do {
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            needsStart = true
            return false
        }
    }

    private func ensureReady() -> Bool {
        guard supportsHaptics else { return false }

        if engine == nil {
            do {
                let created = try CHHapticEngine()
                created.playsHapticsOnly = true
                created.isAutoShutdownEnabled = true
                created.stoppedHandler = { [weak self] _ in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.needsStart = true
                        }
                    }
                }
                created.resetHandler = { [weak self] in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.handleReset()
                        }
                    }
                }
                engine = created
                needsStart = true
                needsRebuild = true
            } catch {
                return false
            }
        }

        if needsRebuild || keyPlayer == nil || modePlayer == nil {
            guard let engine else { return false }
            do {
                keyPlayer = try makeTransientPlayer(
                    on: engine,
                    intensity: Self.keyIntensity,
                    sharpness: Self.keySharpness
                )
                modePlayer = try makeTransientPlayer(
                    on: engine,
                    intensity: Self.modeIntensity,
                    sharpness: Self.modeSharpness
                )
                needsRebuild = false
            } catch {
                keyPlayer = nil
                modePlayer = nil
                needsRebuild = true
                return false
            }
        }

        return keyPlayer != nil && modePlayer != nil
    }

    private func makeTransientPlayer(
        on engine: CHHapticEngine,
        intensity: Float,
        sharpness: Float
    ) throws -> CHHapticPatternPlayer {
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: 0
        )
        let pattern = try CHHapticPattern(events: [event], parameters: [])
        return try engine.makePlayer(with: pattern)
    }

    private func handleReset() {
        keyPlayer = nil
        modePlayer = nil
        needsRebuild = true
        needsStart = true
    }
}
