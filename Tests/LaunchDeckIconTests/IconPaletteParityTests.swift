import Testing

@testable import LaunchDeckCore
@testable import LaunchDeckIcon

/// `LaunchDeckIcon` duplicates four hexes from `DESIGN.md` because it must stay dependency-free —
/// `packaging/icon/make-icon.sh` compiles its sources with a bare `swiftc`. The duplication is
/// pinned here, in the one place that may depend on both targets, so a moved design token fails a
/// test instead of quietly leaving the app icon in last season's colours.
@Suite("Icon palette parity")
struct IconPaletteParityTests {

    @Test func iconPaletteMatchesTheDesignTokens() {
        #expect(IconPalette.canvas.hex == DesignTokens.canvas.hex)
        #expect(IconPalette.canvasSoft.hex == DesignTokens.canvasSoft.hex)
        #expect(IconPalette.ink.hex == DesignTokens.ink.hex)
        #expect(IconPalette.primary.hex == DesignTokens.primary.hex)
    }

    /// The icon is the one surface where brand emerald is unambiguously safe: it is never on screen
    /// beside a status badge. It still has to be the SAME emerald as `running`.
    @Test func theIconDotIsTheRunningEmerald() {
        #expect(IconPalette.primary.hex == DesignTokens.statusRunning.hex)
    }

    @Test func componentDecompositionAgreesAcrossTargets() {
        #expect(IconPalette.primary.red == DesignTokens.primary.red)
        #expect(IconPalette.primary.green == DesignTokens.primary.green)
        #expect(IconPalette.primary.blue == DesignTokens.primary.blue)
    }
}
