import Foundation

/// Locale-extensible language signal provider for dynamic tap-zone algorithms.
///
/// Decoupled from hit-zone geometry so backends (compact n-gram tables, memory-mapped
/// frequency lexicons, bigram/neural models) can be swapped independently of the geometric
/// decision rule, and new languages can be added by supplying a localized model.
public protocol NextCharacterProbabilityProviding: Sendable {
    var localeIdentifier: String { get }

    /// Returns unnormalized positive frequency masses for characters that can continue
    /// `prefix` (where `""` represents the start of a new word).
    ///
    /// Returning `nil` signals that no known words continue `prefix`, allowing dynamic
    /// resolvers to stay completely neutral on out-of-vocabulary words and acronyms.
    func continuationMasses(after prefix: String) -> [Character: Double]?

    /// Maps an accented character to its unaccented base letter when the active keyboard
    /// layout does not have a dedicated physical key for `character` (e.g. `"é"` -> `"e"`).
    func baseCharacter(for character: Character) -> Character
}

public extension NextCharacterProbabilityProviding {
    func baseCharacter(for character: Character) -> Character {
        character
    }
}

/// Lightweight in-memory word-frequency model used for unit tests and small custom lexicons.
public struct InMemoryNextCharacterModel: NextCharacterProbabilityProviding, Sendable {
    public let localeIdentifier: String
    private let entries: [(word: String, weight: Double)]
    private let baseMap: [Character: Character]

    public init(
        localeIdentifier: String = "en",
        wordWeights: [String: Double],
        baseMap: [Character: Character] = [:]
    ) {
        self.localeIdentifier = localeIdentifier
        self.entries = wordWeights.map { ($0.key.lowercased(), $0.value) }
        self.baseMap = baseMap
    }

    public func continuationMasses(after prefix: String) -> [Character: Double]? {
        let lowerPrefix = prefix.lowercased()
        var masses: [Character: Double] = [:]

        for entry in entries where entry.weight > 0 {
            guard entry.word.hasPrefix(lowerPrefix), entry.word.count > lowerPrefix.count else {
                continue
            }
            let nextIndex = entry.word.index(entry.word.startIndex, offsetBy: lowerPrefix.count)
            let nextChar = entry.word[nextIndex]
            guard nextChar.isLetter else { continue }
            masses[nextChar, default: 0] += entry.weight
        }

        return masses.isEmpty ? nil : masses
    }

    public func baseCharacter(for character: Character) -> Character {
        baseMap[character] ?? character
    }
}
