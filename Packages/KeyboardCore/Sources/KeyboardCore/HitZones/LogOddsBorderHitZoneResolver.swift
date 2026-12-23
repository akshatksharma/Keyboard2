import CoreGraphics
import Foundation

/// Tunable parameters for `LogOddsBorderHitZoneResolver`.
public struct LogOddsBorderHitZoneConfig: Equatable, Sendable {
    /// Maximum distance (pt) past a neighboring letter's static `hitFrame` that it may claim.
    public var maxReachPoints: CGFloat
    /// Cap expressed as a fraction of horizontal key pitch so reach scales proportionally on
    /// narrower phones without ever invading a neighboring key's center.
    public var maxReachPitchFraction: CGFloat
    /// Multiplier applied in landscape (0 disables dynamic expansion on wide landscape keys).
    public var landscapeScale: CGFloat
    /// Natural-log odds advantage required per point claimed (0.8 nats/pt = 1.25 pt per e-fold).
    public var oddsPerPoint: Double
    /// Additive smoothing floor relative to total continuation mass so zero-mass keys stay finite.
    public var smoothingEpsilon: Double
    /// Extra drift margin (pt) beyond `claimDistance` so thumb jitter does not flicker a claimed tap.
    public var slideEscapePadding: CGFloat

    public init(
        maxReachPoints: CGFloat = 5.0,
        maxReachPitchFraction: CGFloat = 0.15,
        landscapeScale: CGFloat = 0.0,
        oddsPerPoint: Double = 0.8,
        smoothingEpsilon: Double = 1e-4,
        slideEscapePadding: CGFloat = 2.0
    ) {
        self.maxReachPoints = maxReachPoints
        self.maxReachPitchFraction = maxReachPitchFraction
        self.landscapeScale = landscapeScale
        self.oddsPerPoint = oddsPerPoint
        self.smoothingEpsilon = smoothingEpsilon
        self.slideEscapePadding = slideEscapePadding
    }

    public static let `default` = LogOddsBorderHitZoneConfig()
}

/// Border-distance log-odds hit-zone resolver (inspired by `anomalyco/hex`'s `letterOdds` / `letterReach`).
///
/// Only evaluates taps landing within `effectiveReach` points of a neighboring letter's `hitFrame`.
/// Each nearby letter competes via:
/// `score(k) = ln(mass(k) + epsilon * total) - oddsPerPoint * distance(point, k.hitFrame)`
///
/// Properties:
/// - Zero layout churn and automatic multi-way overlap arbitration (weighted Voronoi at borders).
/// - Zero border distortion on staggered rows when competing letters have equal probability.
/// - Layout- and locale-agnostic: discovers neighbors geometrically and folds unkeyed diacritics
///   onto their base letter key when the layout lacks a dedicated accented key.
@MainActor
public final class LogOddsBorderHitZoneResolver: KeyHitZoneResolving {
    public let id: String = "logOdds"

    private let model: any NextCharacterProbabilityProviding
    private let config: LogOddsBorderHitZoneConfig
    private var cachedPrefix: String?
    private var cachedMasses: [Character: Double]?

    public init(
        model: any NextCharacterProbabilityProviding,
        config: LogOddsBorderHitZoneConfig = .default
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

        let reach = KeyHitZoneGeometry.effectiveMaxReach(
            maxReachPoints: config.maxReachPoints,
            maxReachPitchFraction: config.maxReachPitchFraction,
            landscapeScale: config.landscapeScale,
            attributes: input.attributes,
            isLandscape: input.isLandscape
        )
        guard reach > 0 else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        // Fast spatial short-circuit: interior taps never query the language model.
        var nearby: [(attributes: KeyboardKeyLayoutAttributes, letter: Character, distance: CGFloat)] = []
        nearby.reserveCapacity(4)
        for attr in input.attributes where attr.key.id != physical.key.id {
            guard let letter = KeyHitZoneGeometry.lowercaseLetter(for: attr.key) else { continue }
            let d = KeyHitZoneGeometry.distance(from: input.point, to: attr.hitFrame)
            if d < reach {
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

        let (foldedMasses, total) = Self.foldMasses(
            rawMasses,
            onto: input.attributes,
            model: model
        )
        guard total > 0 else {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let floor = total * config.smoothingEpsilon
        let ownScore = log((foldedMasses[ownLetter] ?? 0) + floor)

        var best = physical
        var bestScore = ownScore
        var bestDistance: CGFloat = 0

        for candidate in nearby {
            let candidateOdds = log((foldedMasses[candidate.letter] ?? 0) + floor)
            let score = candidateOdds - config.oddsPerPoint * Double(candidate.distance)
            if score > bestScore {
                best = candidate.attributes
                bestScore = score
                bestDistance = candidate.distance
            }
        }

        if best.key.id == physical.key.id {
            return KeyHitZoneResolution(unadjusted: physical)
        }

        let escapeDistance = max(reach, bestDistance + config.slideEscapePadding)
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

    private func continuationMasses(after prefix: String) -> [Character: Double]? {
        if cachedPrefix == prefix {
            return cachedMasses
        }
        let result = model.continuationMasses(after: prefix)
        cachedPrefix = prefix
        cachedMasses = result
        return result
    }

    /// Folds accented continuation characters without a dedicated physical key in `attributes`
    /// onto their base letter's key (e.g. `"é"` -> `"e"` on English QWERTY, while `"ñ"` stays
    /// independent on a Spanish layout that has an `"ñ"` key).
    static func foldMasses(
        _ rawMasses: [Character: Double],
        onto attributes: [KeyboardKeyLayoutAttributes],
        model: any NextCharacterProbabilityProviding
    ) -> (masses: [Character: Double], total: Double) {
        var keyedLetters: Set<Character> = []
        keyedLetters.reserveCapacity(32)
        for attr in attributes {
            if let ch = KeyHitZoneGeometry.lowercaseLetter(for: attr.key) {
                keyedLetters.insert(ch)
            }
        }

        var folded: [Character: Double] = [:]
        folded.reserveCapacity(rawMasses.count)
        var total = 0.0
        for (ch, mass) in rawMasses where mass > 0 {
            let target = keyedLetters.contains(ch) ? ch : model.baseCharacter(for: ch)
            folded[target, default: 0] += mass
            total += mass
        }
        return (folded, total)
    }
}
