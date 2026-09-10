import Foundation

/// One sRGB colour from `DESIGN.md`, carried as its 8-bit hex.
///
/// Deliberately not a `Color`/`NSColor`: this target is SwiftUI- and AppKit-free, and a palette
/// that cannot be unit-tested is exactly the kind of table that silently rots. Everything the
/// contrast tests need — linearisation, relative luminance, WCAG ratio — lives here so the numbers
/// in the design brief are assertions rather than comments.
public struct DesignToken: Hashable, Sendable {
    /// Lookup key. For the status palette this is a `ServiceHealth.rawValue`, so the health → colour
    /// mapping is a total function with no per-case switch to keep in sync.
    public let name: String
    /// `0xRRGGBB`.
    public let hex: UInt32

    public init(name: String, hex: UInt32) {
        self.name = name
        self.hex = hex
    }

    public var red8: UInt8 { UInt8((hex >> 16) & 0xFF) }
    public var green8: UInt8 { UInt8((hex >> 8) & 0xFF) }
    public var blue8: UInt8 { UInt8(hex & 0xFF) }

    public var red: Double { Double(red8) / 255.0 }
    public var green: Double { Double(green8) / 255.0 }
    public var blue: Double { Double(blue8) / 255.0 }

    /// WCAG 2.1 relative luminance. The 0.03928 branch is the sRGB transfer function; skipping it
    /// is the classic way a contrast helper returns plausible-but-wrong numbers, so it is pinned by
    /// the black/white anchor test.
    public var relativeLuminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.1 contrast ratio, 1.0 … 21.0. Symmetric.
    public func contrastRatio(against other: DesignToken) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        let lighter = Swift.max(a, b)
        let darker = Swift.min(a, b)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// The whole palette, and the only place a colour value is written down.
///
/// The status palette is an *instrument* palette, not the brand palette. `DESIGN.md`'s "no second
/// accent" rule is broken here on purpose: seven service states cannot be encoded in one hue, and
/// this app's entire value is a status colour a user can trust at a glance.
public enum DesignTokens {

    // MARK: - Surfaces

    public static let canvas = DesignToken(name: "canvas", hex: 0x10_10_10)
    public static let canvasSoft = DesignToken(name: "canvasSoft", hex: 0x1A_1A_1A)
    public static let hairline = DesignToken(name: "hairline", hex: 0x3D_3A_39)
    public static let selection = DesignToken(name: "selection", hex: 0x2A_2F_36)

    // MARK: - Brand

    public static let primary = DesignToken(name: "primary", hex: 0x00_D9_92)
    /// Declared for the app icon and palette completeness. Deliberately NOT surfaced on `Theme`:
    /// the app UI spends emerald on `ServiceHealth.running` and on nothing else.
    public static let primarySoft = DesignToken(name: "primarySoft", hex: 0x2F_D6_A1)
    public static let primaryDeep = DesignToken(name: "primaryDeep", hex: 0x10_B9_81)
    public static let onPrimary = DesignToken(name: "onPrimary", hex: 0x10_10_10)

    // MARK: - Text

    public static let inkStrong = DesignToken(name: "inkStrong", hex: 0xFF_FF_FF)
    public static let ink = DesignToken(name: "ink", hex: 0xF2_F2_F2)
    public static let body = DesignToken(name: "body", hex: 0xBD_BD_BD)
    /// AA at every size, AAA at none (measured 6.19:1 on canvas). Permitted at ≥13 pt only; every
    /// caption-grade role uses `body` instead. `DesignTokenTests` pins that measurement so anyone
    /// who brightens this has to revisit the rule rather than inherit a stale comment.
    public static let mute = DesignToken(name: "mute", hex: 0x8B_94_9E)
    public static let codeInk = DesignToken(name: "codeInk", hex: 0xF5_F6_F7)

    // MARK: - Status

    /// Keyed by `ServiceHealth.rawValue`. `running` is the brand accent — the one emerald in the
    /// app — because a live indicator is what `DESIGN.md` sanctions the accent for.
    public static let statusRunning = DesignToken(name: "running", hex: 0x00_D9_92)
    public static let statusActiveIdle = DesignToken(name: "activeIdle", hex: 0x58_A6_FF)
    public static let statusStopped = DesignToken(name: "stopped", hex: 0xE3_B3_41)
    public static let statusBlocked = DesignToken(name: "blocked", hex: 0xFF_7B_72)
    /// A manager-reported fault. Close to `blocked` on purpose — both mean "bad" — and separated by
    /// shape (`exclamationmark.octagon.fill` versus `xmark.circle.fill`), never by colour alone.
    public static let statusFailed = DesignToken(name: "failed", hex: 0xFF_6B_6B)
    /// Dim on purpose: "the manager holds a name we found no definition for" is a known,
    /// low-stakes, informational fact. Dimness encodes low priority, not uncertainty.
    public static let statusNoDefinition = DesignToken(name: "noDefinition", hex: 0x8B_94_9E)
    /// The BRIGHTEST entry in the status palette, and a test enforces that. On a void-black canvas
    /// a dim glyph pattern-matches to "off", so an honest "we could not read this" must never be
    /// the quietest thing on screen.
    public static let statusUnknown = DesignToken(name: "unknown", hex: 0xC9_D1_D9)

    // MARK: - Introspection

    public static let surfaceTokens: [DesignToken] = [canvas, canvasSoft, hairline, selection]
    public static let brandTokens: [DesignToken] = [primary, primarySoft, primaryDeep, onPrimary]
    public static let textTokens: [DesignToken] = [inkStrong, ink, body, mute, codeInk]
    public static let statusTokens: [DesignToken] = [
        statusRunning, statusActiveIdle, statusStopped, statusBlocked, statusFailed,
        statusNoDefinition, statusUnknown,
    ]

    /// Total over `ServiceHealth.rawValue`; `nil` only for a name that is not in the palette.
    /// `Theme.statusColor(_:)` falls back to `mute` on a miss, and a test proves the miss is
    /// unreachable — the fallback exists so a future seventh state is a dull dot rather than a
    /// crash or, worse, a confident colour.
    public static func statusToken(named name: String) -> DesignToken? {
        statusTokens.first { $0.name == name }
    }

    /// WCAG AA for body text.
    public static let minimumTextContrast = 4.5
    /// The status palette's own floor on `canvas`. 6.0 rather than 7.0 because `noDefinition` is
    /// intentionally `mute`; if this is ever raised, that is the state that has to move.
    public static let statusFloorContrast = 6.0
    /// The status palette's floor on `canvasSoft`, the tighter of the two surfaces.
    public static let statusFloorContrastOnSoft = 5.5
}
