import CoreGraphics
import Foundation
import Testing
@testable import KeyboardCore

@Suite("Dynamic Tap Zones")
struct HitZoneTests {
    private static func portraitAttributes(
        plane: KeyboardPlane = .alphabetic,
        fieldType: KeyboardFieldType = .default
    ) -> (attributes: [KeyboardKeyLayoutAttributes], size: CGSize) {
        let layout = KeyboardLayoutProvider.layout(
            for: plane,
            keyboardType: fieldType,
            needsGlobeKey: false
        )
        let metrics = KeyboardLayoutMetrics.portraitRegularIOS26
        let size = CGSize(width: 393, height: metrics.gridHeight)
        let attrs = KeyboardLayoutCalculator.attributes(for: layout, in: size, metrics: metrics)
        return (attrs, size)
    }

    private static func landscapeAttributes() -> (attributes: [KeyboardKeyLayoutAttributes], size: CGSize) {
        let layout = KeyboardLayoutProvider.layout(
            for: .alphabetic,
            keyboardType: .default,
            needsGlobeKey: false
        )
        let metrics = KeyboardLayoutMetrics.landscapeIOS26
        let size = CGSize(width: 852, height: metrics.gridHeight)
        let attrs = KeyboardLayoutCalculator.attributes(for: layout, in: size, metrics: metrics)
        return (attrs, size)
    }

    private static func key(
        _ rawID: String,
        in attributes: [KeyboardKeyLayoutAttributes]
    ) throws -> KeyboardKeyLayoutAttributes {
        try #require(attributes.first { $0.key.id == KeyID(rawID) })
    }

    // MARK: - Bundled K2LX Lexicon

    @Test("Bundled English K2LX lexicon loads cleanly and returns expected continuation odds")
    func bundledLexiconContinuations() throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let modelUS = try #require(LexiconNextCharacterModel.bundled(locale: "en_US"))
        #expect(model === modelUS)
        #expect(model.localeIdentifier == "en")
        #expect(model.wordCount == 50_000)

        let wordStart = try #require(model.continuationMasses(after: ""))
        #expect((wordStart["t"] ?? 0) > (wordStart["z"] ?? 0))

        let afterT = try #require(model.continuationMasses(after: "t"))
        #expect((afterT["h"] ?? 0) > (afterT["q"] ?? 0))

        let afterTh = try #require(model.continuationMasses(after: "th"))
        #expect((afterTh["e"] ?? 0) > (afterTh["d"] ?? 0) * 100)

        let afterAn = try #require(model.continuationMasses(after: "an"))
        #expect((afterAn["d"] ?? 0) > (afterAn["e"] ?? 0) * 50)

        let afterSq = try #require(model.continuationMasses(after: "sq"))
        #expect((afterSq["u"] ?? 0) > 0)
        #expect((afterSq["i"] ?? 0) == 0)

        #expect(model.continuationMasses(after: "xzq") == nil)
    }

    // MARK: - Token Extraction Guards

    @Test("HitZoneTokenExtractor extracts prose prefixes and rejects handles, URLs, digits, and mid-word edits")
    func tokenExtractorGuards() {
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: nil) == "")
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "") == "")
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "Hello ") == "")
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "Hello Th") == "th")
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "don\u{2019}t") == "don't")

        // Non-word boundaries stay nil so dynamic zones stay neutral.
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "@ak") == nil)
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "https://github.com/fo") == nil)
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "foo_ba") == nil)
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "v2a") == nil)
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "user.") == nil)
        // Mid-word insertion before letters stays neutral.
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "th", contextAfter: "ere") == nil)
        // Before space/punctuation is still active.
        #expect(HitZoneTokenExtractor.activeWordPrefix(contextBefore: "th", contextAfter: " ") == "th")
    }

    // MARK: - Universal Contract Invariants Across Every Algorithm

    @Test("All algorithms preserve key interiors, non-letter keys, and field/plane safety gates", arguments: HitZoneAlgorithm.allCases)
    @MainActor
    func universalAlgorithmInvariants(algorithm: HitZoneAlgorithm) throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let resolver = HitZoneResolverFactory.makeResolver(algorithm: algorithm, model: model)
        let (attrs, size) = Self.portraitAttributes()

        // 1. Every key's visual center always resolves to itself.
        for attr in attrs {
            let center = CGPoint(x: attr.visualFrame.midX, y: attr.visualFrame.midY)
            let input = KeyHitZoneInput(
                point: center,
                attributes: attrs,
                gridSize: size,
                isLandscape: false,
                plane: .alphabetic,
                shiftState: .lowercase,
                traits: .default,
                contextBeforeInput: "th"
            )
            let resolved = try #require(resolver.resolve(input))
            #expect(resolved.attributes.key.id == attr.key.id)
            #expect(!resolved.wasAdjusted)
        }

        // 2. Non-letter keys (Space, Shift, Backspace, Return) are never stolen by letters.
        let space = try Self.key("space", in: attrs)
        let spaceTopEdge = CGPoint(x: space.hitFrame.midX, y: space.hitFrame.minY + 1)
        let spaceResolved = try #require(resolver.resolve(KeyHitZoneInput(
            point: spaceTopEdge,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )))
        #expect(spaceResolved.attributes.key.action == .space)

        // 3. Disabled in secure fields, URL/email fields, autocorrect off, Caps Lock, and landscape.
        let eKey = try Self.key("letter.e", in: attrs)
        let dKey = try Self.key("letter.d", in: attrs)
        let borderX = max(eKey.visualFrame.minX, dKey.visualFrame.minX) + 4
        let tapInD = CGPoint(x: borderX, y: eKey.hitFrame.maxY + 2)

        let restrictedCases: [(TextInputTraits, ShiftState, String)] = [
            (TextInputTraits(keyboardType: .url), .lowercase, "th"),
            (TextInputTraits(keyboardType: .emailAddress), .lowercase, "th"),
            (TextInputTraits(autocorrectionEnabled: false), .lowercase, "th"),
            (TextInputTraits(isSecureTextEntry: true), .lowercase, "th"),
            (.default, .capsLock, "th"),
            (.default, .lowercase, "https://github.com/th")
        ]
        for (traits, shift, context) in restrictedCases {
            let resolved = try #require(resolver.resolve(KeyHitZoneInput(
                point: tapInD,
                attributes: attrs,
                gridSize: size,
                isLandscape: false,
                plane: .alphabetic,
                shiftState: shift,
                traits: traits,
                contextBeforeInput: context
            )))
            #expect(resolved.attributes.key.id == dKey.key.id)
            #expect(!resolved.wasAdjusted)
        }

        // 4. Landscape attenuates dynamic claiming to static boundaries.
        let (landAttrs, landSize) = Self.landscapeAttributes()
        let landE = try Self.key("letter.e", in: landAttrs)
        let landD = try Self.key("letter.d", in: landAttrs)
        let landTapInD = CGPoint(
            x: max(landE.visualFrame.minX, landD.visualFrame.minX) + 4,
            y: landE.hitFrame.maxY + 2
        )
        let landResolved = try #require(resolver.resolve(KeyHitZoneInput(
            point: landTapInD,
            attributes: landAttrs,
            gridSize: landSize,
            isLandscape: true,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )))
        #expect(landResolved.attributes.key.id == landD.key.id)
        #expect(!landResolved.wasAdjusted)
    }

    @Test("Uniform probabilities never distort staggered-row static borders", arguments: HitZoneAlgorithm.allCases)
    @MainActor
    func uniformProbabilitiesPreserveStaticBorders(algorithm: HitZoneAlgorithm) throws {
        var uniformWords: [String: Double] = [:]
        for ch in "abcdefghijklmnopqrstuvwxyz" {
            uniformWords["a\(ch)"] = 1.0
        }
        let uniformModel = InMemoryNextCharacterModel(wordWeights: uniformWords)
        let resolver = HitZoneResolverFactory.makeResolver(algorithm: algorithm, model: uniformModel)
        let (attrs, size) = Self.portraitAttributes()

        // Test near staggered-row corner between i and j (a classic centroid-only failure case).
        let iKey = try Self.key("letter.i", in: attrs)
        let jKey = try Self.key("letter.j", in: attrs)
        let cornerInI = CGPoint(x: iKey.hitFrame.minX + 1.5, y: iKey.hitFrame.maxY - 1.5)
        #expect(iKey.contains(cornerInI))
        #expect(!jKey.contains(cornerInI))

        let resolved = try #require(resolver.resolve(KeyHitZoneInput(
            point: cornerInI,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "a"
        )))
        #expect(resolved.attributes.key.id == iKey.key.id)
        #expect(!resolved.wasAdjusted)
    }

    // MARK: - Dynamic Claiming Behavior

    @Test("Both Log-Odds and Patent 973 dynamically claim high-probability border taps and respect max reach", arguments: [HitZoneAlgorithm.logOdds, HitZoneAlgorithm.patentScaling])
    @MainActor
    func dynamicAlgorithmsClaimLikelyBorderTaps(algorithm: HitZoneAlgorithm) throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let resolver = HitZoneResolverFactory.makeResolver(algorithm: algorithm, model: model)
        let (attrs, size) = Self.portraitAttributes()

        let eKey = try Self.key("letter.e", in: attrs)
        let dKey = try Self.key("letter.d", in: attrs)
        let borderX = max(eKey.visualFrame.minX, dKey.visualFrame.minX) + 4
        let borderY = eKey.hitFrame.maxY

        let twoPtInD = CGPoint(x: borderX, y: borderY + 2.0)
        let twoPtInE = CGPoint(x: borderX, y: borderY - 2.0)
        let deepInD = CGPoint(x: borderX, y: borderY + 12.0)

        // After "th": "e" claims 2pt into "d", while 12pt into "d" stays "d".
        let thBorder = try #require(resolver.resolve(KeyHitZoneInput(
            point: twoPtInD,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )))
        #expect(thBorder.attributes.key.id == eKey.key.id)
        #expect(thBorder.physicalAttributes.key.id == dKey.key.id)
        #expect(thBorder.wasAdjusted)
        #expect(thBorder.slideEscapeDistance != nil)

        let thDeep = try #require(resolver.resolve(KeyHitZoneInput(
            point: deepInD,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )))
        #expect(thDeep.attributes.key.id == dKey.key.id)
        #expect(!thDeep.wasAdjusted)

        // After "an": "d" claims 2pt into "e".
        let anBorder = try #require(resolver.resolve(KeyHitZoneInput(
            point: twoPtInE,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "an"
        )))
        #expect(anBorder.attributes.key.id == dKey.key.id)
        #expect(anBorder.physicalAttributes.key.id == eKey.key.id)
        #expect(anBorder.wasAdjusted)

        // After "sq": "u" claims 2pt into "i".
        let uKey = try Self.key("letter.u", in: attrs)
        let iKey = try Self.key("letter.i", in: attrs)
        let twoPtInI = CGPoint(x: uKey.hitFrame.maxX + 2.0, y: uKey.visualFrame.midY)
        #expect(iKey.contains(twoPtInI))
        let sqBorder = try #require(resolver.resolve(KeyHitZoneInput(
            point: twoPtInI,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "sq"
        )))
        #expect(sqBorder.attributes.key.id == uKey.key.id)
        #expect(sqBorder.wasAdjusted)
    }

    @Test("Accented continuations without a physical key fold onto their base letter key")
    @MainActor
    func unkeyedDiacriticFolding() throws {
        let model = InMemoryNextCharacterModel(
            localeIdentifier: "fr",
            wordWeights: ["café": 100.0],
            baseMap: ["é": "e"]
        )
        let resolver = HitZoneResolverFactory.makeResolver(algorithm: .logOdds, model: model)
        let (attrs, size) = Self.portraitAttributes()

        let eKey = try Self.key("letter.e", in: attrs)
        let dKey = try Self.key("letter.d", in: attrs)
        let twoPtInD = CGPoint(
            x: max(eKey.visualFrame.minX, dKey.visualFrame.minX) + 4,
            y: eKey.hitFrame.maxY + 2.0
        )

        let resolved = try #require(resolver.resolve(KeyHitZoneInput(
            point: twoPtInD,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "caf"
        )))
        #expect(resolved.attributes.key.id == eKey.key.id)
        #expect(resolved.wasAdjusted)
    }

    // MARK: - Backspace Rejection Cooldown & Composition

    @Test("Deleting a dynamically claimed letter suppresses dynamic claiming on the immediate retry tap")
    @MainActor
    func backspaceCooldownAllowsIntentionalRetry() throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let resolver = HitZoneResolverFactory.makeResolver(algorithm: .logOdds, model: model)
        let (attrs, size) = Self.portraitAttributes()

        let eKey = try Self.key("letter.e", in: attrs)
        let dKey = try Self.key("letter.d", in: attrs)
        let twoPtInD = CGPoint(
            x: max(eKey.visualFrame.minX, dKey.visualFrame.minX) + 4,
            y: eKey.hitFrame.maxY + 2.0
        )

        let input = KeyHitZoneInput(
            point: twoPtInD,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )

        // First tap is dynamically claimed by "e".
        let first = try #require(resolver.resolve(input))
        #expect(first.attributes.key.id == eKey.key.id)
        #expect(first.wasAdjusted)
        resolver.didCommit(first, at: twoPtInD)

        // User backspaces "e" -> immediate retry on the exact same border spot gets physical "d".
        resolver.didDeleteBackward(contextBefore: "th")
        let retry = try #require(resolver.resolve(input))
        #expect(retry.attributes.key.id == dKey.key.id)
        #expect(!retry.wasAdjusted)

        // Committing the retry clears suppression for subsequent words.
        resolver.didCommit(retry, at: twoPtInD)
        let later = try #require(resolver.resolve(input))
        #expect(later.attributes.key.id == eKey.key.id)
        #expect(later.wasAdjusted)
    }

    @Test("ChainedHitZoneResolver composes multiple resolvers while preserving original physical key")
    @MainActor
    func chainedResolverPreservesPhysicalKey() throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let chain = ChainedHitZoneResolver(stages: [
            StaticHitZoneResolver(),
            LogOddsBorderHitZoneResolver(model: model)
        ])
        let (attrs, size) = Self.portraitAttributes()
        let eKey = try Self.key("letter.e", in: attrs)
        let dKey = try Self.key("letter.d", in: attrs)
        let twoPtInD = CGPoint(
            x: max(eKey.visualFrame.minX, dKey.visualFrame.minX) + 4,
            y: eKey.hitFrame.maxY + 2.0
        )

        let resolved = try #require(chain.resolve(KeyHitZoneInput(
            point: twoPtInD,
            attributes: attrs,
            gridSize: size,
            isLandscape: false,
            plane: .alphabetic,
            shiftState: .lowercase,
            traits: .default,
            contextBeforeInput: "th"
        )))
        #expect(resolved.attributes.key.id == eKey.key.id)
        #expect(resolved.physicalAttributes.key.id == dKey.key.id)
        #expect(resolved.wasAdjusted)
    }

    // MARK: - KeyboardController Integration

    @Test("KeyboardController resolves dynamic taps against post-commit shadow context and bumps display version on swap")
    @MainActor
    func controllerRolloverAndRuntimeSwap() throws {
        let model = try #require(LexiconNextCharacterModel.bundled(locale: "en"))
        let proxy = MockTextDocumentProxy(traits: .default)
        let controller = KeyboardController(
            documentProxy: proxy,
            hitZoneResolver: HitZoneResolverFactory.makeResolver(algorithm: .logOdds, model: model),
            suggestionExecution: .immediate
        )
        let (attrs, size) = Self.portraitAttributes()
        let sKey = try Self.key("letter.s", in: attrs)
        let qKey = try Self.key("letter.q", in: attrs)
        let uKey = try Self.key("letter.u", in: attrs)
        let iKey = try Self.key("letter.i", in: attrs)

        let twoPtInI = CGPoint(x: uKey.hitFrame.maxX + 2.0, y: uKey.visualFrame.midY)

        // Commit "s" then flush "q" (mirroring two-thumb rollover before resolving next tap).
        controller.commit(sKey.key)
        controller.commit(qKey.key)
        let resolved = try #require(controller.resolveKeyHit(
            at: twoPtInI,
            in: attrs,
            gridSize: size,
            isLandscape: false
        ))
        #expect(resolved.attributes.key.id == uKey.key.id)
        #expect(resolved.wasAdjusted)

        // Swapping to `.static` at runtime bumps hitZoneDisplayVersion and immediately disables claiming.
        let versionBefore = controller.hitZoneDisplayVersion
        controller.setHitZoneResolver(HitZoneResolverFactory.makeResolver(algorithm: .static, model: model))
        #expect(controller.hitZoneDisplayVersion != versionBefore)

        let staticResolved = try #require(controller.resolveKeyHit(
            at: twoPtInI,
            in: attrs,
            gridSize: size,
            isLandscape: false
        ))
        #expect(staticResolved.attributes.key.id == iKey.key.id)
        #expect(!staticResolved.wasAdjusted)
    }
}
