import CoreGraphics
import Foundation

/// Shared safety decorator ("bouncer") wrapping any dynamic `KeyHitZoneResolving` algorithm.
///
/// Enforces universal typing invariants once so individual hit-zone algorithms can remain
/// pure geometry/probability math without duplicating guardrails:
/// - Never activates outside `.alphabetic` letter keys in prose fields with autocorrect on.
/// - Never steals non-letter keys (Space, Shift, Backspace, Return, Globe, 123, URL symbols).
/// - Stays neutral during Caps Lock, inside handles/URLs/paths/digits, or mid-word edits.
/// - Suppresses dynamic claiming on the immediate retry tap after deleting a claimed letter
///   (inspired by U.S. Patent 8,232,973's delete-and-retype safeguard).
@MainActor
public final class GatedHitZoneResolver: KeyHitZoneResolving {
    public var id: String { wrapped.id }

    private let wrapped: any KeyHitZoneResolving
    private let enablesBackspaceCooldown: Bool

    /// True if the most recently committed character was dynamically claimed from a neighbor.
    private var lastCommittedWasAdjusted = false
    /// Set to `true` when the user deletes a dynamically-claimed character so the very next
    /// tap resolves purely statically and never fights an intentional retry.
    private var suppressNextTap = false

    public init(
        wrapping resolver: any KeyHitZoneResolving,
        enablesBackspaceCooldown: Bool = true
    ) {
        self.wrapped = resolver
        self.enablesBackspaceCooldown = enablesBackspaceCooldown
    }

    public func resolve(_ input: KeyHitZoneInput) -> KeyHitZoneResolution? {
        guard let physical = KeyHitZoneGeometry.staticHit(at: input.point, in: input.attributes) else {
            return nil
        }

        // Universal fast-path gates.
        guard !suppressNextTap,
              input.plane == .alphabetic,
              input.traits.keyboardType.takesWords,
              input.traits.autocorrectionEnabled,
              !input.traits.isSecureTextEntry,
              input.shiftState != .capsLock,
              KeyHitZoneGeometry.lowercaseLetter(for: physical.key) != nil,
              HitZoneTokenExtractor.activeWordPrefix(
                  contextBefore: input.contextBeforeInput,
                  contextAfter: input.contextAfterInput
              ) != nil else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        guard let candidate = wrapped.resolve(input),
              KeyHitZoneGeometry.lowercaseLetter(for: candidate.attributes.key) != nil else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        return KeyHitZoneResolution(
            attributes: candidate.attributes,
            physicalAttributes: physical,
            slideEscapeDistance: candidate.attributes.key.id == physical.key.id
                ? nil
                : candidate.slideEscapeDistance
        )
    }

    public func didCommit(_ resolution: KeyHitZoneResolution, at point: CGPoint) {
        suppressNextTap = false
        lastCommittedWasAdjusted = resolution.wasAdjusted
        wrapped.didCommit(resolution, at: point)
    }

    public func didSlideRetarget(
        from initial: KeyHitZoneResolution,
        to final: KeyboardKeyLayoutAttributes,
        at point: CGPoint
    ) {
        suppressNextTap = false
        lastCommittedWasAdjusted = false
        wrapped.didSlideRetarget(from: initial, to: final, at: point)
    }

    public func didDeleteBackward(contextBefore: String?) {
        if enablesBackspaceCooldown && lastCommittedWasAdjusted {
            suppressNextTap = true
        }
        lastCommittedWasAdjusted = false
        wrapped.didDeleteBackward(contextBefore: contextBefore)
    }

    public func didResetContext() {
        lastCommittedWasAdjusted = false
        suppressNextTap = false
        wrapped.didResetContext()
    }

    public func warmUp() {
        wrapped.warmUp()
    }

    public func purgeCaches() {
        wrapped.purgeCaches()
    }
}
