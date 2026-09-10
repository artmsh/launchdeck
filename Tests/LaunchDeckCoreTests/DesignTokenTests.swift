import Foundation
import Testing

@testable import LaunchDeckCore

@Suite("Design tokens")
struct DesignTokenTests {

    // MARK: - Colour maths

    @Test func hexDecomposesToSRGBComponents() {
        let token = DesignToken(name: "t", hex: 0x00_D9_92)
        #expect(token.red8 == 0x00)
        #expect(token.green8 == 0xD9)
        #expect(token.blue8 == 0x92)
        #expect(abs(token.red - 0.0) < 1e-9)
        #expect(abs(token.green - 217.0 / 255.0) < 1e-9)
        #expect(abs(token.blue - 146.0 / 255.0) < 1e-9)
    }

    /// Guards the sRGB linearisation. Without the 0.03928 / 2.4 branch the ratios stay plausible
    /// and are wrong by enough to pass a floor the palette does not actually clear.
    @Test func relativeLuminanceMatchesTheWCAGAnchors() {
        #expect(abs(DesignToken(name: "w", hex: 0xFF_FF_FF).relativeLuminance - 1.0) < 1e-9)
        #expect(abs(DesignToken(name: "k", hex: 0x00_00_00).relativeLuminance - 0.0) < 1e-9)
    }

    @Test func contrastRatioIsSymmetricAndBounded() {
        let white = DesignToken(name: "w", hex: 0xFF_FF_FF)
        let black = DesignToken(name: "k", hex: 0x00_00_00)
        #expect(abs(white.contrastRatio(against: black) - 21.0) < 0.01)
        #expect(abs(black.contrastRatio(against: white) - 21.0) < 0.01)
        #expect(abs(white.contrastRatio(against: white) - 1.0) < 1e-9)

        for token in DesignTokens.statusTokens {
            let forward = token.contrastRatio(against: DesignTokens.canvas)
            let reverse = DesignTokens.canvas.contrastRatio(against: token)
            #expect(abs(forward - reverse) < 1e-9)
        }
    }

    // MARK: - Text contrast

    @Test(arguments: DesignTokens.textTokens)
    func everyTextTokenClearsAAOnCanvas(_ token: DesignToken) {
        let ratio = token.contrastRatio(against: DesignTokens.canvas)
        #expect(
            ratio >= DesignTokens.minimumTextContrast,
            "\(token.name) is \(ratio):1 on canvas")
    }

    /// `canvasSoft` is the tighter of the two surfaces and is what breaks first if it is lightened.
    @Test(arguments: DesignTokens.textTokens)
    func everyTextTokenClearsAAOnCanvasSoft(_ token: DesignToken) {
        let ratio = token.contrastRatio(against: DesignTokens.canvasSoft)
        #expect(
            ratio >= DesignTokens.minimumTextContrast,
            "\(token.name) is \(ratio):1 on canvasSoft")
    }

    /// The second assertion deliberately pins a FAILURE. It is the measurement behind the "mute at
    /// ≥13 pt only" rule, so brightening `mute` forces someone to lift that restriction on purpose
    /// instead of inheriting a stale comment.
    @Test func captionGradeTextUsesBodyBecauseMuteIsAAOnly() {
        #expect(DesignTokens.body.contrastRatio(against: DesignTokens.canvas) >= 7.0)
        #expect(DesignTokens.mute.contrastRatio(against: DesignTokens.canvas) < 7.0)
    }

    // MARK: - Status contrast

    @Test(arguments: DesignTokens.statusTokens)
    func everyStatusTokenClearsTheStatusFloorOnBothSurfaces(_ token: DesignToken) {
        let onCanvas = token.contrastRatio(against: DesignTokens.canvas)
        let onSoft = token.contrastRatio(against: DesignTokens.canvasSoft)
        #expect(onCanvas >= DesignTokens.statusFloorContrast, "\(token.name) is \(onCanvas):1")
        #expect(onSoft >= DesignTokens.statusFloorContrastOnSoft, "\(token.name) is \(onSoft):1")
    }

    /// THE UNKNOWN RULE, as an executable invariant. It fails the moment somebody dims unknown
    /// toward "quiet grey" — which is precisely the regression that makes an honest "we could not
    /// read this" read as a confident "not running".
    @Test func unknownIsTheLoudestStatusOnThePalette() {
        let unknown = DesignTokens.statusUnknown.contrastRatio(against: DesignTokens.canvas)
        for token in DesignTokens.statusTokens where token.name != "unknown" {
            let other = token.contrastRatio(against: DesignTokens.canvas)
            #expect(unknown > other, "unknown \(unknown):1 is not louder than \(token.name) \(other):1")
        }
    }

    /// Before this palette, `noDefinition` and `unknown` shared one tint: the state that means "we
    /// found out, there is no definition" looked identical to "we could not find out".
    @Test func everyStatusTokenIsAPairwiseDistinctColour() {
        let hexes = DesignTokens.statusTokens.map(\.hex)
        #expect(Set(hexes).count == hexes.count)
    }

    // MARK: - The One-Emerald Rule, at the palette level

    @Test func theBrandAccentIsSpentOnRunningAndNothingElse() {
        #expect(DesignTokens.statusRunning.hex == DesignTokens.primary.hex)

        let brand = Set(DesignTokens.brandTokens.map(\.hex))
        for token in DesignTokens.statusTokens where token.name != "running" {
            #expect(!brand.contains(token.hex), "\(token.name) collides with a brand token")
        }
    }

    // MARK: - Health → token

    /// Makes `Theme.statusColor`'s `mute` fallback unreachable in practice, and fails loudly if an
    /// eighth `ServiceHealth` case is ever added without a colour.
    @Test(arguments: ServiceHealth.allCases)
    func everyHealthResolvesToAStatusToken(_ health: ServiceHealth) {
        #expect(DesignTokens.statusToken(named: health.rawValue) != nil)
    }

    @Test func theStatusPaletteHasNoTokenWithoutAHealth() {
        let healths = Set(ServiceHealth.allCases.map(\.rawValue))
        for token in DesignTokens.statusTokens {
            #expect(healths.contains(token.name), "\(token.name) maps to no ServiceHealth")
        }
    }

    /// "Never encode state by colour alone", as a test: if two states collapse to one silhouette,
    /// colour becomes the sole channel and the palette floor above stops meaning anything.
    @Test func healthSymbolsAreDistinct() {
        let symbols = ServiceHealth.allCases.map(\.symbolName)
        #expect(Set(symbols).count == symbols.count)
        #expect(symbols.count == 7)
    }

    /// Pins the UNKNOWN chip's contract in Core, where it is testable, rather than in a view where
    /// it is not.
    @Test func onlyUnknownShowsTheLiteralChip() {
        #expect(ServiceHealth.allCases.filter(\.showsLiteralChip) == [.unknown])
    }

    @Test(arguments: ServiceHealth.allCases)
    func everyExplanationIsAFullSentenceNotABareLabel(_ health: ServiceHealth) {
        #expect(health.explanation.count > health.label.count)
        #expect(health.explanation.hasSuffix("."))
    }
}
