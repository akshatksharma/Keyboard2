import Foundation

/// Selectable hit-zone resolution algorithms for runtime A/B switching and experimentation.
public enum HitZoneAlgorithm: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Border-distance log-odds tug-of-war (hex-inspired, default).
    case logOdds
    /// Dynamic hit-region area scaling (U.S. Patent No. 8,232,973 Mechanism #1).
    case patentScaling
    /// Unadjusted static edge-to-edge hit frames (baseline / off).
    case `static`

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .logOdds: "Log-Odds"
        case .patentScaling: "Patent 973"
        case .static: "Off"
        }
    }
}

/// Factory wiring selectable algorithms with shared safety gating and localized lexicon models.
@MainActor
public enum HitZoneResolverFactory {
    public static func makeResolver(
        algorithm: HitZoneAlgorithm,
        model: (any NextCharacterProbabilityProviding)?
    ) -> any KeyHitZoneResolving {
        switch algorithm {
        case .static:
            return StaticHitZoneResolver()
        case .logOdds:
            guard let model else { return StaticHitZoneResolver() }
            return GatedHitZoneResolver(wrapping: LogOddsBorderHitZoneResolver(model: model))
        case .patentScaling:
            guard let model else { return StaticHitZoneResolver() }
            return GatedHitZoneResolver(wrapping: PatentAreaScalingHitZoneResolver(model: model))
        }
    }
}

/// Persists the active `HitZoneAlgorithm` in the shared App Group so changes made in the
/// companion app take effect immediately inside the Keyboard Extension.
public struct HitZoneSettingsStore: Sendable {
    public static let defaultAppGroupID = KeyboardThemeStore.defaultAppGroupID
    private static let selectedAlgorithmKey = "keyboard2.selectedHitZoneAlgorithm"

    private let appGroupID: String

    public init(appGroupID: String = Self.defaultAppGroupID) {
        self.appGroupID = appGroupID
    }

    public func loadSelectedAlgorithm() -> HitZoneAlgorithm {
        let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        guard let raw = defaults.string(forKey: Self.selectedAlgorithmKey),
              let match = HitZoneAlgorithm(rawValue: raw) else {
            return .logOdds
        }
        return match
    }

    public func saveSelectedAlgorithm(_ algorithm: HitZoneAlgorithm) {
        let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        defaults.set(algorithm.rawValue, forKey: Self.selectedAlgorithmKey)
    }
}
