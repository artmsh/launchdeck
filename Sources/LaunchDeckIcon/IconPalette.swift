import CoreGraphics
import Foundation

/// One sRGB colour, carried as its 8-bit hex so a test can assert the exact DESIGN.md token.
/// Deliberately not `NSColor`/`Color`: this target must stay AppKit- and SwiftUI-free so that
/// `packaging/icon/make-icon.sh` can compile it with a bare `swiftc` invocation.
public struct IconColor: Equatable, Sendable {
    public let hex: UInt32

    public init(hex: UInt32) {
        self.hex = hex
    }

    public var red8: UInt8 { UInt8((hex >> 16) & 0xFF) }
    public var green8: UInt8 { UInt8((hex >> 8) & 0xFF) }
    public var blue8: UInt8 { UInt8(hex & 0xFF) }

    public var red: Double { Double(red8) / 255.0 }
    public var green: Double { Double(green8) / 255.0 }
    public var blue: Double { Double(blue8) / 255.0 }

    public func cgColor(alpha: Double = 1.0) -> CGColor {
        CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            components: [CGFloat(red), CGFloat(green), CGFloat(blue), CGFloat(alpha)])
            ?? CGColor(gray: 0, alpha: CGFloat(alpha))
    }
}

/// The icon's palette, taken from `DESIGN.md` (voltagent) and nothing else.
///
/// These four values are duplicated from `DESIGN.md`'s `colors:` block rather than imported,
/// because `LaunchDeckIcon` must not depend on any other target (see above). The duplication is
/// pinned by `IconGeometryTests.paletteMatchesDesignTokens()`, so a drift in the design tokens
/// fails a test instead of quietly leaving the icon in last season's colours.
public enum IconPalette {
    /// `colors.canvas` — the bottom of the tile gradient.
    public static let canvas = IconColor(hex: 0x10_10_10)
    /// `colors.canvas-soft` — the top of the tile gradient.
    public static let canvasSoft = IconColor(hex: 0x1A_1A_1A)
    /// `colors.ink` — the bracket pair.
    public static let ink = IconColor(hex: 0xF2_F2_F2)
    /// `colors.primary` — the seated service dot. The single accent, exactly as the brand uses it.
    public static let primary = IconColor(hex: 0x00_D9_92)

    /// Baked shadow colour. Apple's own tiles cast pure black, not a tinted shadow.
    public static let shadow = IconColor(hex: 0x00_00_00)
    /// Inner rim. `colors.hairline` (#3d3a39) was measured and rejected: it is a warm grey and
    /// reads brown against the emerald at 512 px. White at ~10% keeps the edge neutral.
    public static let rim = IconColor(hex: 0xFF_FF_FF)
}
