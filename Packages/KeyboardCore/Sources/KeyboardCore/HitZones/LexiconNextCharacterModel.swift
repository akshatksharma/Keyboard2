#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Read-only memory-mapped binary frequency lexicon (`K2LX` v1) powering sub-millisecond
/// next-character continuation queries with zero dirty memory footprint.
///
/// Binary layout (little-endian, 4-byte aligned):
/// - Header (32 B): magic `"K2LX"`, version `1`, `wordCount`, `blobByteCount`,
///   `letterCount`, 8-byte null-padded `localeTag`, `flags`.
/// - Alphabet table (`letterCount * 8` B): `(unicodeScalar: UInt32, code: UInt8, baseCode: UInt8, reserved: UInt16)`.
/// - Depth-0 masses (`(letterCount + 1) * 4` B): precomputed word-start `Float32` frequency sums.
/// - Depth-1 masses (`(letterCount + 1)^2 * 4` B): precomputed 1-letter prefix `Float32` frequency sums.
/// - Offsets table (`(wordCount + 1) * 4` B): sorted lexicographical `UInt32` offsets into blob.
/// - Unigram costs (`wordCount` B, padded to 4 B): quantized `UInt8` negative log-probability (`byte / 8.0` nats).
/// - Word code blob (`blobByteCount` B): packed 1-byte letter codes.
public final class LexiconNextCharacterModel: NextCharacterProbabilityProviding, @unchecked Sendable {
    private static let magic: UInt32 = 0x584C_324B // "K2LX"
    private static let supportedVersion: UInt32 = 1
    private static let headerBytes = 32
    /// Precomputed `exp(-byte / 8.0)` lookup table for quantized unigram costs.
    private static let frequencyLUT: [Double] = (0..<256).map { exp(-Double($0) / 8.0) }

    private final class BundledCache: @unchecked Sendable {
        private let lock = NSLock()
        private var models: [String: LexiconNextCharacterModel] = [:]

        func load(locale: String) -> LexiconNextCharacterModel? {
            let normalized = Self.normalize(locale)
            lock.lock()
            if let existing = models[normalized] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            guard let url = Self.resourceURL(for: normalized),
                  let loaded = LexiconNextCharacterModel(url: url) else {
                return nil
            }

            lock.lock()
            defer { lock.unlock() }
            if let existing = models[normalized] {
                return existing
            }
            models[normalized] = loaded
            return loaded
        }

        private static func normalize(_ locale: String) -> String {
            let lowered = locale.lowercased().replacingOccurrences(of: "_", with: "-")
            if let dash = lowered.firstIndex(of: "-") {
                return String(lowered[..<dash])
            }
            return lowered.isEmpty ? "en" : lowered
        }

        private static func resourceURL(for localeCode: String) -> URL? {
            if let url = Bundle.module.url(forResource: localeCode, withExtension: "k2lex") {
                return url
            }
            return Bundle.module.url(
                forResource: localeCode,
                withExtension: "k2lex",
                subdirectory: "Resources"
            )
        }
    }

    private static let bundledCache = BundledCache()

    /// Loads and caches the bundled `.k2lex` lexicon for `locale` (e.g. `"en"`, `"en_US"`).
    public static func bundled(locale: String = "en") -> LexiconNextCharacterModel? {
        bundledCache.load(locale: locale)
    }

    public let localeIdentifier: String
    public let wordCount: Int
    public let byteCount: Int

    private let base: UnsafeRawPointer
    private let letterCount: Int
    private let stride: Int
    private let codes: [Character: UInt8]
    private let characters: [Character]
    private let baseCharacters: [Character: Character]
    private let apostropheCode: UInt8

    private let depth0At: Int
    private let depth1At: Int
    private let offsetsAt: Int
    private let unigramAt: Int
    private let blobAt: Int

    public init?(url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= Self.headerBytes else { return nil }
        let size = Int(info.st_size)

        guard let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0),
              mapped != MAP_FAILED else {
            return nil
        }

        let base = UnsafeRawPointer(mapped)
        func u32(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }

        guard u32(0) == Self.magic, u32(4) == Self.supportedVersion else {
            munmap(mapped, size)
            return nil
        }

        let words = Int(u32(8))
        let blobBytes = Int(u32(12))
        let letters = Int(u32(16))
        guard words > 0, letters > 0, letters < 255 else {
            munmap(mapped, size)
            return nil
        }

        let localeBytes = (0..<8)
            .map { base.load(fromByteOffset: 20 + $0, as: UInt8.self) }
            .prefix { $0 != 0 }
        let locale = String(decoding: localeBytes, as: UTF8.self)

        let alphabetAt = Self.headerBytes
        let stride = letters + 1
        let depth0At = alphabetAt + letters * 8
        let depth1At = depth0At + stride * 4
        let offsetsAt = depth1At + stride * stride * 4
        let unigramAt = offsetsAt + (words + 1) * 4
        var blobAt = unigramAt + words
        blobAt += (4 - blobAt % 4) % 4

        guard blobAt + blobBytes == size else {
            munmap(mapped, size)
            return nil
        }

        var codes: [Character: UInt8] = [:]
        codes.reserveCapacity(letters)
        var characters = [Character](repeating: " ", count: stride)
        var baseCodeTable = [UInt8](repeating: 0, count: stride)

        for i in 0..<letters {
            let at = alphabetAt + i * 8
            guard let scalar = Unicode.Scalar(u32(at)) else {
                munmap(mapped, size)
                return nil
            }
            let code = Int(base.load(fromByteOffset: at + 4, as: UInt8.self))
            let baseCode = base.load(fromByteOffset: at + 5, as: UInt8.self)
            guard code >= 1, code <= letters, baseCode >= 1, Int(baseCode) <= letters else {
                munmap(mapped, size)
                return nil
            }
            let ch = Character(scalar)
            codes[ch] = UInt8(code)
            characters[code] = ch
            baseCodeTable[code] = baseCode
        }

        var baseCharMap: [Character: Character] = [:]
        baseCharMap.reserveCapacity(letters)
        for code in 1...letters {
            let ch = characters[code]
            let baseCh = characters[Int(baseCodeTable[code])]
            if ch != baseCh {
                baseCharMap[ch] = baseCh
            }
        }

        self.base = base
        self.byteCount = size
        self.localeIdentifier = locale.isEmpty ? "en" : locale
        self.wordCount = words
        self.letterCount = letters
        self.stride = stride
        self.codes = codes
        self.characters = characters
        self.baseCharacters = baseCharMap
        self.apostropheCode = codes["'"] ?? 0
        self.depth0At = depth0At
        self.depth1At = depth1At
        self.offsetsAt = offsetsAt
        self.unigramAt = unigramAt
        self.blobAt = blobAt
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), byteCount)
    }

    public func baseCharacter(for character: Character) -> Character {
        baseCharacters[character] ?? character
    }

    public func continuationMasses(after prefix: String) -> [Character: Double]? {
        if prefix.isEmpty {
            return readPrecomputedTable(atByteOffset: depth0At)
        }

        var encoded: [UInt8] = []
        encoded.reserveCapacity(prefix.count)
        for ch in prefix.lowercased() {
            guard let code = codes[ch] else { return nil }
            encoded.append(code)
        }

        if encoded.count == 1 {
            let rowOffset = depth1At + Int(encoded[0]) * stride * 4
            return readPrecomputedTable(atByteOffset: rowOffset)
        }

        var lo = 0
        var hi = wordCount
        for (depth, targetByte) in encoded.enumerated() {
            (lo, hi) = narrow(lo, hi, depth: depth, target: Int(targetByte))
            if lo >= hi { return nil }
        }

        let depth = encoded.count
        var massByCode = [Double](repeating: 0, count: stride)
        var any = false

        for i in lo..<hi {
            let nextCode = byte(ofWord: i, atDepth: depth)
            guard nextCode > 0, nextCode != Int(apostropheCode) else { continue }
            let costByte = Int(base.load(fromByteOffset: unigramAt + i, as: UInt8.self))
            massByCode[nextCode] += Self.frequencyLUT[costByte]
            any = true
        }

        guard any else { return nil }
        var result: [Character: Double] = [:]
        result.reserveCapacity(16)
        for code in 1...letterCount where massByCode[code] > 0 {
            result[characters[code]] = massByCode[code]
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Private Binary Helpers

    private func readPrecomputedTable(atByteOffset tableOffset: Int) -> [Character: Double]? {
        var result: [Character: Double] = [:]
        result.reserveCapacity(letterCount)
        for code in 1...letterCount {
            let bits = UInt32(littleEndian: base.loadUnaligned(
                fromByteOffset: tableOffset + code * 4,
                as: UInt32.self
            ))
            let mass = Double(Float(bitPattern: bits))
            if mass > 0 {
                result[characters[code]] = mass
            }
        }
        return result.isEmpty ? nil : result
    }

    @inline(__always)
    private func wordStart(_ index: Int) -> Int {
        Int(UInt32(littleEndian: base.loadUnaligned(
            fromByteOffset: offsetsAt + index * 4,
            as: UInt32.self
        )))
    }

    @inline(__always)
    private func byte(ofWord index: Int, atDepth depth: Int) -> Int {
        let start = wordStart(index)
        let end = wordStart(index + 1)
        guard depth < end - start else { return -1 }
        return Int(base.load(fromByteOffset: blobAt + start + depth, as: UInt8.self))
    }

    private func narrow(_ lo: Int, _ hi: Int, depth: Int, target: Int) -> (Int, Int) {
        var low = lo
        var high = hi
        while low < high {
            let mid = (low + high) >> 1
            if byte(ofWord: mid, atDepth: depth) < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let rangeStart = low

        high = hi
        while low < high {
            let mid = (low + high) >> 1
            if byte(ofWord: mid, atDepth: depth) <= target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return (rangeStart, low)
    }
}
