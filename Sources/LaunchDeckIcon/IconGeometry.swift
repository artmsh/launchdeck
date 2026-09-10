import CoreGraphics
import Foundation

// Provenance of every constant in this file. None of it is folklore; each number was measured
// this session from Apple's own shipping icons, and the measurement is recorded so the next
// person can re-measure rather than re-guess.
//
//   Tile fraction. `/System/Applications/Utilities/Terminal.app` and Activity Monitor.app both
//   measure 0.8035 of the canvas at icon_128x128@2x.png (alpha bbox (16,18,240,242) at 256 px);
//   824/1024 = 0.8046875 is that number expressed on the 1024 grid. Apple varies it PER SIZE and
//   does not downsample one master: Terminal's icon_16x16.png bbox is (1,1,15,15) = 0.875 and
//   icon_16x16@2x.png is (3,3,29,29) = 0.8125. The icon this replaces filled 0.899 and rendered
//   visibly fatter than every Dock neighbour.
//
//   Corner. A radius x exponent sweep minimising RMSE against those same alpha edges fits
//   n = 3.0, r = 0.316 * side (RMSE 0.264 px). The replaced icon best-fit n = 2.0 exactly — a
//   plain circular round-rect at the folklore r = 185.4 — which is why its corners read wrong
//   beside stock icons.
//
//   Shadow. Measured from the alpha column below the tile in the same icon_128x128@2x.png: pure
//   black, peak alpha 33/255 = 0.13, falling 33,33,27,21,15,11,7,5,3,2,1 over ~11 px at 256 px.
//   Scaled to the 1024 grid that is sigma 13 and offset y +8. Apple bakes NO shadow below 128 px.
//
// The one thing here that is ours, not Apple's: `snapsGlyphToPixelGrid`. See `IconArtwork`.

/// Everything the renderer needs for ONE slot of the iconset, in device pixels.
///
/// Every size is drawn natively from these numbers. Rendering a 1024 master and downsampling it
/// cannot be correct, because the tile fraction, the shadow and the glow all differ per size —
/// that is exactly how the previous 16 px slot turned to mush.
public struct IconGeometry: Equatable, Sendable {
    /// Point size of the slot (the `128` in `icon_128x128@2x.png`).
    public let pt: Int
    /// Backing scale of the slot (the `@2x`).
    public let scale: Int
    /// Device pixels on a side.
    public let px: Int

    public init(pt: Int, scale: Int) {
        self.pt = pt
        self.scale = scale
        self.px = pt * scale
    }

    // MARK: - Iconset slots

    /// The ten slots `iconutil` needs to emit a complete `.icns`. The committed baseline this
    /// replaces had only nine: `ic10` (512x512@2x, 1024 px) was absent, so macOS had no
    /// full-resolution representation to scale from.
    public static let iconsetSlots: [(pt: Int, scale: Int)] = [
        (16, 1), (16, 2), (32, 1), (32, 2), (128, 1),
        (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
    ]

    public static func iconsetFilename(pt: Int, scale: Int) -> String {
        let suffix = scale == 1 ? "" : "@\(scale)x"
        return "icon_\(pt)x\(pt)\(suffix).png"
    }

    public var iconsetFilename: String { Self.iconsetFilename(pt: pt, scale: scale) }

    // MARK: - Tile

    /// Fraction of the canvas the opaque tile occupies. Per size, from Apple's measurements above.
    public var tileFraction: Double {
        if px <= 16 { return 0.875 }
        if px <= 32 { return 0.8125 }
        return 824.0 / 1024.0
    }

    public var canvasSide: Double { Double(px) }
    public var tileSide: Double { canvasSide * tileFraction }

    public var tileRect: CGRect {
        let side = tileSide
        let inset = (canvasSide - side) / 2
        return CGRect(x: inset, y: inset, width: side, height: side)
    }

    /// Apple's continuous corner, not a circular one.
    public var superellipseExponent: Double { 3.0 }
    public static let cornerRadiusFraction = 0.316
    public var cornerRadius: Double { tileSide * Self.cornerRadiusFraction }

    // MARK: - Depth

    /// Apple bakes no shadow below 128 px, and a grey halo under a 16 px tile is just dirt.
    public var drawsShadow: Bool { px >= 128 }
    /// A sub-pixel rim below 128 px lands as a grey fringe, never as an edge.
    public var drawsRim: Bool { px >= 128 }
    /// Below 64 px the glow has fewer pixels than the dot and only muddies the gap that makes
    /// the 16 px reading work.
    public var drawsGlow: Bool { px >= 64 }

    /// Opacity does NOT scale with size: it is a colour, not a length.
    public var shadowOpacity: Double { 0.13 }
    public var shadowBlurSigma: Double { 13.0 * canvasSide / 1024.0 }
    public var shadowOffsetY: Double { 8.0 * canvasSide / 1024.0 }
    public var rimOpacity: Double { 26.0 / 255.0 }
    public var rimWidth: Double { max(1.0, 3.0 * canvasSide / 1024.0) }
    public var glowOpacity: Double { 0.30 }

    // MARK: - Glyph — "[ * ]", a service seated inside its fully-qualified domain

    /// Fractions of `tileSide`. Absolute values are exposed below because every constraint on
    /// them is a device-pixel constraint.
    public static let bracketStrokeFraction = 0.1165
    public static let railOuterHalfWidthFraction = 0.3495
    public static let bracketHalfHeightFraction = 0.2718
    public static let serifLengthFraction = 0.1650
    public static let dotRadiusFraction = 0.1165

    /// Thickness of the bracket rail and of its serifs.
    public var bracketStroke: Double { tileSide * Self.bracketStrokeFraction }
    /// Distance from the tile centre to the OUTER face of a bracket rail.
    public var railOuterHalfWidth: Double { tileSide * Self.railOuterHalfWidthFraction }
    /// Half the height of a bracket, serifs included.
    public var bracketHalfHeight: Double { tileSide * Self.bracketHalfHeightFraction }
    /// How far a serif reaches inward from the rail's outer face.
    public var serifLength: Double { tileSide * Self.serifLengthFraction }
    public var dotRadius: Double { tileSide * Self.dotRadiusFraction }

    /// Clear dark space between a rail's inner face and the dot. The first geometry tried had
    /// 0.19 px here and the dot fused to the brackets at 16 px.
    public var glyphInnerGap: Double { (railOuterHalfWidth - bracketStroke) - dotRadius }

    /// Below 64 px the glyph is quantised onto the device grid before it is filled.
    ///
    /// Not cosmetic and not removable: unsnapped, the 16 px rail's second column lands at 0.74
    /// coverage (~179/255) and the dot's outer columns at ~0.5, so the three bands blur into each
    /// other and the icon fails the one requirement it has at that size. Snapped, the rails are
    /// solid ink, the gaps are untouched canvas, and the dot is a clean four-pixel core.
    public var snapsGlyphToPixelGrid: Bool { px <= 32 }
}
