import CoreGraphics
import Foundation

/// Tunable parameters for `PatentAreaScalingHitZoneResolver` (U.S. Patent 8,232,973 Mechanism #1).
public struct PatentAreaScalingHitZoneConfig: Equatable, Sendable {
    /// Positive scaling constant `K` in `A_Total(i) = A_Visible(i) * (1 + P(i) * K)`.
    /// At `K = 1.2`, a letter with `P(i) = 0.75` grows its effective hit area by 1.9x (~1.38x per axis),
    /// subject to the safety reach cap below so key centers can never be hijacked.
    public var expansionConstantK: Double
    /// Hard reach cap (pt) past a neighboring key's static `hitFrame`.
    public var maxReachPoints: CGFloat
    /// Hard reach cap as a fraction of horizontal key pitch.
    public var maxReachPitchFraction: CGFloat
    /// Multiplier applied to `K` in landscape (attenuates `K -> 0` as key icons grow wider than a fingertip).
    public var landscapeKScale: Double
    /// Minimum probability advantage (`P(neighbor) - P(stock)`) required to arbitrate an overlap
    /// away from the physical key, ensuring zero border distortion when probabilities are equal.
    public var minProbabilityMargin: Double
    /// Extra drift margin (pt) beyond claim distance for slide-off rescue.
    public var slideEscapePadding: CGFloat

    public init(
        expansionConstantK: Double = 1.2,
        maxReachPoints: CGFloat = 6.5,
        maxReachPitchFraction: CGFloat = 0.18,
        landscapeKScale: Double = 0.0,
        minProbabilityMargin: Double = 0.04,
        slideEscapePadding: CGFloat = 2.0
    ) {
        self.expansionConstantK = expansionConstantK
        self.maxReachPoints = maxReachPoints
        self.maxReachPitchFraction = maxReachPitchFraction
        self.landscapeKScale = landscapeKScale
        self.minProbabilityMargin = minProbabilityMargin
        self.slideEscapePadding = slideEscapePadding
    }

    public static let `default` = PatentAreaScalingHitZoneConfig()
}

/// Dynamic hit-region scaling resolver modeled directly on U.S. Patent No. 8,232,973 (Mechanism #1):
/// `A_Total(i) = A_Visible(i) * (1 + P(i) * K)`.
///
/// For each letter key `i`, its hidden hit area expands symmetrically around its static `hitFrame`
/// proportionally to `sqrt(1 + P(i) * K) - 1`, capped by `effectiveMaxReach` so no neighboring key
/// can ever swallow another key's interior. When multiple expanded regions overlap at `point`,
/// arbitration picks the candidate whose probability and normalized containment depth win out,
/// while preserving exact static boundaries when neighboring probabilities are equal.
@MainActor
public final class PatentAreaScalingHitZoneResolver: KeyHitZoneResolving {
    public let id: String = "patentScaling"

    private let model: any NextCharacterProbabilityProviding
    private let config: PatentAreaScalingHitZoneConfig
    private var cachedPrefix: String?
    private var cachedMasses: [Character: Double]?

    public init(
        model: any NextCharacterProbabilityProviding,
        config: PatentAreaScalingHitZoneConfig = .default
    ) {
        self.model = model
        self.config = config
    }

    public func resolve(_ input: KeyHitZoneInput) -> KeyHitZoneResolution? {
        guard let physical = KeyHitZoneGeometry.staticHit(at: input.point, in: input.attributes) else {
            return nil
        }

        guard let ownLetter = KeyHitZoneGeometry.lowercaseLetter(for: physical.key) else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let effectiveK = input.isLandscape
            ? (config.expansionConstantK * config.landscapeKScale)
            : config.expansionConstantK
        let maxReach = KeyHitZoneGeometry.effectiveMaxReach(
            maxReachPoints: config.maxReachPoints,
            maxReachPitchFraction: config.maxReachPitchFraction,
            landscapeScale: CGFloat(config.landscapeKScale),
            attributes: input.attributes,
            isLandscape: input.isLandscape
        )
        guard effectiveK > 0, maxReach > 0 else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        // Spatial fast-path: if no neighbor letter is within `maxReach`, return physical immediately.
        var nearby: [(attributes: KeyboardKeyLayoutAttributes, letter: Character, distance: CGFloat)] = []
        nearby.reserveCapacity(4)
        for attr in input.attributes where attr.key.id != physical.key.id {
            guard let letter = KeyHitZoneGeometry.lowercaseLetter(for: attr.key) else { continue }
            let d = KeyHitZoneGeometry.distance(from: input.point, to: attr.hitFrame)
            if d < maxReach {
                nearby.append((attr, letter, d))
            }
        }
        guard !nearby.isEmpty else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        guard let prefix = HitZoneTokenExtractor.activeWordPrefix(
            contextBefore: input.contextBeforeInput,
            contextAfter: input.contextAfterInput
        ),
        let rawMasses = continuationMasses(after: prefix) else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let (foldedMasses, total) = LogOddsBorderHitZoneResolver.foldMasses(
            rawMasses,
            onto: input.attributes,
            model: model
        )
        guard total > 0 else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let ownProb = (foldedMasses[ownLetter] ?? 0) / total

        // Overlap arbitration: a neighboring key's expanded rect `A_Total = A_Visible * (1 + P * K)`
        // must contain `point` AND hold a meaningful probability advantage over `physical`
        // (weighted by how deeply `point` sits inside the neighbor's hidden margin).
        var best = physical
        var bestMarginScore = 0.0
        var bestDistance: CGFloat = 0

        for candidate in nearby {
            let p = (foldedMasses[candidate.letter] ?? 0) / total
            let probAdvantage = p - ownProb
            guard probAdvantage > config.minProbabilityMargin else { continue }

            let expanded = expandedHitFrame(
                for: candidate.attributes,
                probability: p,
                k: effectiveK,
                maxReach: maxReach
            )
            guard expanded.contains(input.point) else { continue }

            // Linear depth inside the hidden margin: 1.0 right at the border, tapering to 0 at edge.
            let maxExpand = max(
                0.001,
                min(
                    maxReach,
                    (expanded.width - candidate.attributes.hitFrame.width) / 2.0
                )
            )
            let depthFactor = max(0.0, 1.0 - Double(candidate.distance / maxExpand))
            let marginScore = probAdvantage * (0.5 + 0.5 * depthFactor)

            if marginScore > bestMarginScore {
                best = candidate.attributes
                bestMarginScore = marginScore
                bestDistance = candidate.distance
            }
        }

        if best.key.id == physical.key.id {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let escapeDistance = max(maxReach, bestDistance + config.slideEscapePadding)
        return KeyHitZoneResolution(
            attributes: best,
            physicalAttributes: physical,
            slideEscapeDistance: escapeDistance
        )
    }

    public func warmUp() {
        _ = continuationMasses(after: "")
    }

    public func purgeCaches() {
        cachedPrefix = nil
        cachedMasses = nil
    }

    // MARK: - Helpers

    private func expandedHitFrame(
        for attributes: KeyboardKeyLayoutAttributes,
        probability: Double,
        k: Double,
        maxReach: CGFloat
    ) -> CGRect {
        // Area scales by `(1 + P * K)` -> each axis scales by `sqrt(1 + P * K)`.
        let linearScale = CGFloat(sqrt(1.0 + max(0.0, probability) * k))
        let expandX = min(maxReach, attributes.visualFrame.width * (linearScale - 1.0) / 2.0)
        let expandY = min(maxReach, attributes.visualFrame.height * (linearScale - 1.0) / 2.0)
        return attributes.hitFrame.insetBy(dx: -expandX, dy: -expandY)
    }

    private func continuationMasses(after prefix: String) -> [Character: Double]? {
        if cachedPrefix == prefix {
            return cachedMasses
        }
        let result = model.continuationMasses(after: prefix)
        cachedPrefix = prefix
        cachedMasses = result
        return result
    }
}
