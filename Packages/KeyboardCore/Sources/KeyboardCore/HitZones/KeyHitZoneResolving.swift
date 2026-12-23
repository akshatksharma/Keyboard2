import CoreGraphics
import Foundation

/// Immutable snapshot passed to a hit-zone resolver on touch-down.
///
/// Using a value struct allows future algorithms to consume additional signals
/// (e.g. previous word, inter-tap timing, or contact radius) without breaking
/// existing conformers.
public struct KeyHitZoneInput: Sendable {
    public let point: CGPoint
    public let attributes: [KeyboardKeyLayoutAttributes]
    public let gridSize: CGSize
    public let isLandscape: Bool
    public let plane: KeyboardPlane
    public let shiftState: ShiftState
    public let traits: TextInputTraits
    public let contextBeforeInput: String?
    public let contextAfterInput: String?
    public let localeIdentifier: String

    public init(
        point: CGPoint,
        attributes: [KeyboardKeyLayoutAttributes],
        gridSize: CGSize,
        isLandscape: Bool,
        plane: KeyboardPlane,
        shiftState: ShiftState,
        traits: TextInputTraits,
        contextBeforeInput: String?,
        contextAfterInput: String? = nil,
        localeIdentifier: String = "en"
    ) {
        self.point = point
        self.attributes = attributes
        self.gridSize = gridSize
        self.isLandscape = isLandscape
        self.plane = plane
        self.shiftState = shiftState
        self.traits = traits
        self.contextBeforeInput = contextBeforeInput
        self.contextAfterInput = contextAfterInput
        self.localeIdentifier = localeIdentifier
    }
}

/// Output of a hit-zone resolver for a single touch-down point.
public struct KeyHitZoneResolution: Equatable, Sendable {
    /// Winning key (drives callout, pressed highlight, and text commit).
    public let attributes: KeyboardKeyLayoutAttributes
    /// Unadjusted geometric key whose static hit frame contains the touch point.
    public let physicalAttributes: KeyboardKeyLayoutAttributes
    /// Optional slide-off cushion (pt outside `attributes.hitFrame`) telling the touch controller
    /// how far a held finger must drag before escaping back to the physical key under the finger.
    public let slideEscapeDistance: CGFloat?

    public init(
        attributes: KeyboardKeyLayoutAttributes,
        physicalAttributes: KeyboardKeyLayoutAttributes,
        slideEscapeDistance: CGFloat? = nil
    ) {
        self.attributes = attributes
        self.physicalAttributes = physicalAttributes
        self.slideEscapeDistance = slideEscapeDistance
    }

    public init(unadjusted attributes: KeyboardKeyLayoutAttributes) {
        self.attributes = attributes
        self.physicalAttributes = attributes
        self.slideEscapeDistance = nil
    }

    public var wasAdjusted: Bool {
        attributes.key.id != physicalAttributes.key.id
    }
}

/// Swappable hit-zone strategy boundary.
///
/// Stateless algorithms (static, log-odds border reach, patent hit-area scaling, Gaussian)
/// only need to implement `resolve(_:)`. Stateful algorithms (backspace damping, personal
/// centroid adaptation) can opt into the lifecycle hooks with zero changes to the touch pipeline.
@MainActor
public protocol KeyHitZoneResolving {
    var id: String { get }

    func resolve(_ input: KeyHitZoneInput) -> KeyHitZoneResolution?

    func didCommit(_ resolution: KeyHitZoneResolution, at point: CGPoint)
    func didSlideRetarget(
        from initial: KeyHitZoneResolution,
        to final: KeyboardKeyLayoutAttributes,
        at point: CGPoint
    )
    func didDeleteBackward(contextBefore: String?)
    func didResetContext()
    func warmUp()
    func purgeCaches()
}

public extension KeyHitZoneResolving {
    func didCommit(_ resolution: KeyHitZoneResolution, at point: CGPoint) {}
    func didSlideRetarget(
        from initial: KeyHitZoneResolution,
        to final: KeyboardKeyLayoutAttributes,
        at point: CGPoint
    ) {}
    func didDeleteBackward(contextBefore: String?) {}
    func didResetContext() {}
    func warmUp() {}
    func purgeCaches() {}
}

/// Pure static baseline resolver using exact edge-to-edge layout hit frames.
@MainActor
public struct StaticHitZoneResolver: KeyHitZoneResolving, Sendable {
    public let id: String = "static"

    public init() {}

    public func resolve(_ input: KeyHitZoneInput) -> KeyHitZoneResolution? {
        guard let physical = KeyHitZoneGeometry.staticHit(at: input.point, in: input.attributes) else {
            return nil
        }
        return KeyHitZoneResolution(unadjusted: physical)
    }
}

/// Composes multiple resolvers sequentially (e.g. personal centroid shift followed by
/// next-letter linguistic bias), preserving the original unadjusted `physicalAttributes`
/// while forwarding all feedback hooks to each stage.
@MainActor
public final class ChainedHitZoneResolver: KeyHitZoneResolving {
    public let id: String
    private let stages: [any KeyHitZoneResolving]

    public init(id: String = "chained", stages: [any KeyHitZoneResolving]) {
        self.id = id
        self.stages = stages
    }

    public func resolve(_ input: KeyHitZoneInput) -> KeyHitZoneResolution? {
        guard let physical = KeyHitZoneGeometry.staticHit(at: input.point, in: input.attributes) else {
            return nil
        }

        var current = KeyHitZoneResolution(unadjusted: physical)
        for stage in stages {
            if let next = stage.resolve(input) {
                let escape: CGFloat? = switch (current.slideEscapeDistance, next.slideEscapeDistance) {
                case let (a?, b?): max(a, b)
                case let (a?, nil): a
                case let (nil, b?): b
                case (nil, nil): nil
                }
                current = KeyHitZoneResolution(
                    attributes: next.attributes,
                    physicalAttributes: physical,
                    slideEscapeDistance: next.attributes.key.id == physical.key.id ? nil : escape
                )
            }
        }
        return current
    }

    public func didCommit(_ resolution: KeyHitZoneResolution, at point: CGPoint) {
        for stage in stages { stage.didCommit(resolution, at: point) }
    }

    public func didSlideRetarget(
        from initial: KeyHitZoneResolution,
        to final: KeyboardKeyLayoutAttributes,
        at point: CGPoint
    ) {
        for stage in stages { stage.didSlideRetarget(from: initial, to: final, at: point) }
    }

    public func didDeleteBackward(contextBefore: String?) {
        for stage in stages { stage.didDeleteBackward(contextBefore: contextBefore) }
    }

    public func didResetContext() {
        for stage in stages { stage.didResetContext() }
    }

    public func warmUp() {
        for stage in stages { stage.warmUp() }
    }

    public func purgeCaches() {
        for stage in stages { stage.purgeCaches() }
    }
}

/// Shared layout-agnostic geometry and key-classification helpers for hit-zone resolvers.
public enum KeyHitZoneGeometry {
    /// Static geometric hit-test matching `KeyboardLayoutCalculator`'s zero-dead-zone frames.
    public static func staticHit(
        at point: CGPoint,
        in attributes: [KeyboardKeyLayoutAttributes]
    ) -> KeyboardKeyLayoutAttributes? {
        attributes.first { $0.contains(point) }
    }

    /// Euclidean distance from `point` to the closest edge of `rect` (0 when inside `rect`).
    public static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// Lowercase single-letter character for an alphabetic letter key, or `nil` for
    /// function keys, space, symbols, and digits.
    public static func lowercaseLetter(for key: KeyboardKey) -> Character? {
        guard case let .character(lower, _) = key.action,
              lower.count == 1,
              let ch = lower.first,
              ch.isLetter else {
            return nil
        }
        return ch
    }

    /// Estimates horizontal center-to-center key pitch from row 0 letter keys.
    public static func letterPitchX(in attributes: [KeyboardKeyLayoutAttributes]) -> CGFloat {
        var firstX: CGFloat?
        for attr in attributes where attr.row == 0 && lowercaseLetter(for: attr.key) != nil {
            if let prev = firstX {
                let delta = attr.visualFrame.midX - prev
                if delta > 0 { return delta }
            }
            firstX = attr.visualFrame.midX
        }
        if let firstLetter = attributes.first(where: { lowercaseLetter(for: $0.key) != nil }) {
            return max(24, firstLetter.hitFrame.width)
        }
        return 38
    }

    /// Computes effective max reach (pt) scaled to physical key pitch so wide landscape keys
    /// automatically attenuate dynamic expansion (matching U.S. Patent 8,232,973's K -> 0 scaling).
    public static func effectiveMaxReach(
        maxReachPoints: CGFloat,
        maxReachPitchFraction: CGFloat,
        landscapeScale: CGFloat,
        attributes: [KeyboardKeyLayoutAttributes],
        isLandscape: Bool
    ) -> CGFloat {
        let pitch = letterPitchX(in: attributes)
        let base = min(maxReachPoints, pitch * maxReachPitchFraction)
        let scaled = isLandscape ? (base * landscapeScale) : base
        return max(0, scaled)
    }
}

/// Extracts the active alphabetic word prefix before the cursor while rejecting handles,
/// URLs, file paths, identifiers, and numeric tokens where dynamic zones should stay off.
public enum HitZoneTokenExtractor {
    private static let nonWordPrefixes: Set<Character> = ["@", "/", ".", "#", "_", "-", ":"]

    /// Returns the lowercased alphabetic prefix currently being typed (empty string `""` at the
    /// start of a new word), or `nil` when the cursor is inside a non-word token or mid-word.
    public static func activeWordPrefix(
        contextBefore: String?,
        contextAfter: String? = nil
    ) -> String? {
        // Never warp hit zones while inserting letters in front of an existing letter.
        if let nextChar = contextAfter?.first, nextChar.isLetter {
            return nil
        }

        guard let before = contextBefore, !before.isEmpty else {
            return ""
        }

        var start = before.endIndex
        while start > before.startIndex {
            let prev = before.index(before: start)
            let ch = before[prev]
            if ch.isLetter {
                start = prev
            } else if ch == "'" || ch == "\u{2019}" {
                // Allow internal apostrophes (e.g. "don't") only when preceded by a letter.
                guard start < before.endIndex,
                      prev > before.startIndex,
                      before[before.index(before: prev)].isLetter else {
                    break
                }
                start = prev
            } else {
                break
            }
        }

        if start == before.endIndex {
            // At a boundary right after a separator: reject immediately following path/handle/digit chars.
            if let last = before.last,
               last.isNumber || nonWordPrefixes.contains(last) || last == "'" || last == "\u{2019}" {
                return nil
            }
            return ""
        }

        // Token started directly after a handle, URL slash, dot, underscore, digit, etc. -> stay off.
        if start > before.startIndex {
            let boundary = before[before.index(before: start)]
            if boundary.isNumber || nonWordPrefixes.contains(boundary) {
                return nil
            }
        }

        let token = String(before[start...])
        guard let first = token.first, first.isLetter else { return nil }
        return token
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()
    }
}
