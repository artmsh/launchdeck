import CoreGraphics
import Foundation
import Testing

import LaunchDeckIcon

/// Every constant asserted here was measured from Apple's shipping icons; the provenance is in the
/// header of `IconGeometry.swift`. These tests exist so a later "tidy-up" cannot quietly return the
/// icon to the state issue #5 was filed about: a 9-slot `.icns` with a circular corner, a tile 12%
/// too fat, and a 16 px rendering that is an unreadable smear.
///
/// No fixtures. This unit parses no external output; everything below is rendered in-process with
/// CoreGraphics, which is the same code path `packaging/icon/make-icon.sh` compiles.
struct IconGeometryTests {

    // MARK: - Slots

    @Test func iconsetSlotsCoverAllTenSizes() {
        #expect(IconGeometry.iconsetSlots.count == 10)
        let names = Set(
            IconGeometry.iconsetSlots.map { IconGeometry.iconsetFilename(pt: $0.pt, scale: $0.scale) })
        #expect(names == [
            "icon_16x16.png", "icon_16x16@2x.png",
            "icon_32x32.png", "icon_32x32@2x.png",
            "icon_128x128.png", "icon_128x128@2x.png",
            "icon_256x256.png", "icon_256x256@2x.png",
            "icon_512x512.png", "icon_512x512@2x.png",
        ])
    }

    /// The Unknown Rule in this unit's idiom. An enumeration that produces fewer entries than it
    /// claims must fail loudly, not ship a confident-looking short result — and the artifact this
    /// replaces did exactly that: nine slots packed without complaint, `ic10` silently absent, so
    /// macOS had no 1024 px representation and invented one by scaling.
    ///
    /// The other two layers of the same guard: the driver exits non-zero naming any slot it could
    /// not encode, and `make-icon.sh` re-extracts the PACKED `.icns` and names the missing slots.
    @Test func everySlotRendersSoTheGeneratorCannotShipAShortIconset() {
        var rendered = 0
        for slot in IconGeometry.iconsetSlots {
            let geometry = IconGeometry(pt: slot.pt, scale: slot.scale)
            #expect(
                IconArtwork.makeImage(geometry: geometry) != nil,
                "slot \(geometry.iconsetFilename) did not render")
            rendered += 1
        }
        #expect(rendered == 10)
    }

    @Test func pixelDimensionsMatchSlot() {
        var sizes: Set<Int> = []
        for slot in IconGeometry.iconsetSlots {
            let geometry = IconGeometry(pt: slot.pt, scale: slot.scale)
            #expect(geometry.px == slot.pt * slot.scale)
            sizes.insert(geometry.px)
        }
        #expect(sizes == [16, 32, 64, 128, 256, 512, 1024])
    }

    // MARK: - Tile

    /// Terminal.app's own slots: icon_16x16.png bbox (1,1,15,15) = 0.875, icon_16x16@2x.png bbox
    /// (3,3,29,29) = 0.8125, icon_128x128@2x.png bbox (16,18,240,242) = 0.8035 ~ 824/1024.
    @Test func tileFractionMatchesMeasuredApple() {
        #expect(IconGeometry(pt: 16, scale: 1).tileFraction == 0.875)
        #expect(IconGeometry(pt: 32, scale: 1).tileFraction == 0.8125)
        #expect(IconGeometry(pt: 16, scale: 2).tileFraction == 0.8125)
        for slot in [(64, 1), (128, 1), (128, 2), (256, 2), (512, 2)] {
            let geometry = IconGeometry(pt: slot.0, scale: slot.1)
            #expect(geometry.tileFraction == 824.0 / 1024.0)
        }
        // The icon this replaces filled 0.899 of its canvas and read visibly fatter than every
        // Dock neighbour.
        #expect(IconGeometry(pt: 512, scale: 2).tileSide == 824.0)
    }

    @Test func cornerIsAppleSuperellipseNotACircle() {
        let geometry = IconGeometry(pt: 512, scale: 2)
        // n == 2.0 is a plain circular round-rect; the replaced icon best-fit exactly that.
        #expect(geometry.superellipseExponent == 3.0)
        #expect(abs(IconGeometry.cornerRadiusFraction - 0.316) < 1e-9)
        #expect(abs(geometry.cornerRadius - 260.384) < 0.5)
        // The folklore value someone reached for last time.
        #expect(abs(geometry.cornerRadius - 185.4) > 1.0)
    }

    @Test func shadowRimGlowThresholds() {
        for px in [16, 32, 64] {
            let geometry = IconGeometry(pt: px, scale: 1)
            #expect(geometry.drawsShadow == false)
            #expect(geometry.drawsRim == false)
        }
        for px in [128, 256, 512] {
            let geometry = IconGeometry(pt: px, scale: 1)
            #expect(geometry.drawsShadow)
            #expect(geometry.drawsRim)
        }
        #expect(IconGeometry(pt: 512, scale: 2).drawsShadow)
        #expect(IconGeometry(pt: 512, scale: 2).drawsRim)

        #expect(IconGeometry(pt: 16, scale: 1).drawsGlow == false)
        #expect(IconGeometry(pt: 32, scale: 1).drawsGlow == false)
        for px in [64, 128, 256, 512] {
            #expect(IconGeometry(pt: px, scale: 1).drawsGlow)
        }
    }

    @Test func shadowParametersMatchMeasuredApple() {
        let large = IconGeometry(pt: 512, scale: 2)
        #expect(large.shadowOpacity == 0.13)
        #expect(large.shadowBlurSigma == 13.0)
        #expect(large.shadowOffsetY == 8.0)

        let quarter = IconGeometry(pt: 256, scale: 1)
        // Opacity is a colour and does not scale; blur and offset are lengths and do.
        #expect(quarter.shadowOpacity == 0.13)
        #expect(quarter.shadowBlurSigma == 3.25)
        #expect(quarter.shadowOffsetY == 2.0)
    }

    // MARK: - Glyph metrics

    @Test func glyphFitsInsideTileWithMargin() {
        for slot in IconGeometry.iconsetSlots {
            let geometry = IconGeometry(pt: slot.pt, scale: slot.scale)
            #expect(2 * geometry.railOuterHalfWidth <= 0.72 * geometry.tileSide)
            #expect(2 * geometry.bracketHalfHeight <= 0.58 * geometry.tileSide)
        }
    }

    /// The first geometry tried had `dotRadius` 0.115 and `railOuterHalfWidth` 0.225 of the
    /// CANVAS, which left 0.19 px here; the dot fused to the brackets at 16 px and the mark became
    /// a blob.
    @Test func dotClearsBracketsAtSixteenPixels() {
        let geometry = IconGeometry(pt: 16, scale: 1)
        #expect(geometry.glyphInnerGap >= 1.0)
    }

    /// The ideal gap above is not what reaches the screen at 16 and 32 px: the glyph is snapped
    /// onto the device grid there, and rounding can only shrink the gap. At 16 px the snapped gap
    /// is exactly 1.0 px, which is the floor — a small tweak to the fractions could collapse it to
    /// zero without failing any test above.
    @Test func renderedGlyphGapSurvivesPixelSnapping() {
        for slot in IconGeometry.iconsetSlots {
            let geometry = IconGeometry(pt: slot.pt, scale: slot.scale)
            #expect(
                IconArtwork.renderedGlyphInnerGap(geometry: geometry) >= 1.0,
                "gap collapsed at \(geometry.px)px")
        }
        #expect(IconGeometry(pt: 16, scale: 1).snapsGlyphToPixelGrid)
        #expect(IconGeometry(pt: 32, scale: 1).snapsGlyphToPixelGrid)
        #expect(IconGeometry(pt: 64, scale: 1).snapsGlyphToPixelGrid == false)
    }

    // MARK: - Palette

    /// The deliberate coupling to the app's design tokens. If `DESIGN.md` moves the accent, this
    /// fails loudly instead of leaving the icon quietly out of the app's aesthetic. A cross-target
    /// parity test against the app's own `DesignTokens` belongs here once that type exists.
    @Test func paletteMatchesDesignTokens() {
        #expect(IconPalette.primary.hex == 0x00_D9_92)      // colors.primary
        #expect(IconPalette.ink.hex == 0xF2_F2_F2)          // colors.ink
        #expect(IconPalette.canvas.hex == 0x10_10_10)       // colors.canvas
        #expect(IconPalette.canvasSoft.hex == 0x1A_1A_1A)   // colors.canvas-soft

        #expect(IconPalette.primary.red8 == 0)
        #expect(IconPalette.primary.green8 == 0xD9)
        #expect(IconPalette.primary.blue8 == 0x92)
        #expect(IconPalette.ink.red == 242.0 / 255.0)
    }

    // MARK: - Rendering

    @Test func renderProducesSquircleTileAndNoFullBleed() {
        let geometry = IconGeometry(pt: 512, scale: 1)
        let image = Rendered(geometry: geometry)

        #expect(image.alpha(0, 0) == 0)                  // not a full-bleed square
        #expect(image.alpha(256, 256) == 255)

        // The extreme corner of the TILE's bounding box is outside the rounded corner.
        let tile = geometry.tileRect
        #expect(image.alpha(Int(tile.minX) + 1, Int(tile.minY) + 1) == 0)

        // The opaque tile is the acceptance fact: content ~824/1024 of the canvas.
        let opaque = image.bbox(minimumAlpha: 250)
        #expect(abs(Double(opaque.width) - geometry.tileSide) <= 1.0)
        #expect(abs(Double(opaque.width) / geometry.canvasSide - geometry.tileFraction) < 0.005)

        // Alpha > 0 also catches the shadow's gaussian tail, which reaches ~0.88 of the canvas and
        // says nothing about the tile. 8/255 is where the baked shadow stops being visible, so
        // this is the bound a human comparing Dock neighbours would measure.
        let visible = image.bbox(minimumAlpha: 8)
        let fraction = Double(visible.width) / geometry.canvasSide
        #expect(fraction >= 0.80 && fraction <= 0.87)
    }

    /// The executable form of "it must read at 16 px", and the test the replaced icon fails: its
    /// six elements collapsed into a green/yellow smear at this size.
    @Test func sixteenPixelMidRowReadsAsBracketDotBracket() {
        let image = Rendered(geometry: IconGeometry(pt: 16, scale: 1))
        enum Band: Equatable { case dark, ink, emerald }
        var runs: [(Band, Int)] = []
        for x in 0..<16 {
            let p = image.pixel(x, 8)
            let band: Band
            if p.r > 180 && p.g > 180 && p.b > 180 { band = .ink }
            else if p.g > 180 && p.r < 80 { band = .emerald }
            else { band = .dark }
            if let last = runs.last, last.0 == band { runs[runs.count - 1].1 += 1 }
            else { runs.append((band, 1)) }
        }
        #expect(runs.map { $0.0 } == [.dark, .ink, .dark, .emerald, .dark, .ink, .dark])
        guard runs.count == 7 else { return }
        #expect(runs[1].1 >= 2)     // left rail
        #expect(runs[2].1 >= 1)     // unbroken dark separation
        #expect(runs[3].1 >= 3)     // emerald core
        #expect(runs[4].1 >= 1)
        #expect(runs[5].1 >= 2)     // right rail
    }

    @Test func glyphIsCentredAndSymmetric() {
        let geometry = IconGeometry(pt: 512, scale: 1)
        let image = Rendered(geometry: geometry)

        // Compared in the context's own premultiplied bytes. Unpremultiplying first would
        // amplify a single-LSB rasteriser difference at alpha 81 into a difference of 3.
        //
        // Two device-level effects keep this from being exact at 512 px, and neither is geometry:
        // the scanline rasteriser rounds edge coverage per span, and the glow is a blurred mask
        // composited over the tile. Measured, that is 7 pixels out of 131,072 at 2/255 and the
        // rest at 0 or 1. The 16 px slot has neither shadow nor glow and its glyph is snapped to
        // the grid, so it is held tighter — that is where an off-by-half-stroke in the two-sided
        // bracket loop would show up as a whole column.
        #expect(worstMirrorDifference(image) <= 2)
        #expect(worstMirrorDifference(Rendered(geometry: IconGeometry(pt: 16, scale: 1))) <= 1)

        var count = 0.0, sumX = 0.0, sumY = 0.0
        for y in 0..<image.px {
            for x in 0..<image.px {
                let p = image.pixel(x, y)
                guard p.g > 180, p.r < 80, p.a > 200 else { continue }
                count += 1
                sumX += Double(x) + 0.5
                sumY += Double(y) + 0.5
            }
        }
        #expect(count > 0)
        #expect(abs(sumX / count - geometry.canvasSide / 2) <= 0.5)
        #expect(abs(sumY / count - geometry.canvasSide / 2) <= 0.5)
    }
}

private func diff(_ a: UInt8, _ b: UInt8) -> Int { abs(Int(a) - Int(b)) }

/// Largest per-channel difference between the image and its horizontal mirror.
private func worstMirrorDifference(_ image: Rendered) -> Int {
    var worst = 0
    for y in 0..<image.px {
        for x in 0..<(image.px / 2) {
            let a = image.pixel(x, y), b = image.pixel(image.px - 1 - x, y)
            worst = max(
                worst,
                max(max(diff(a.r, b.r), diff(a.g, b.g)), max(diff(a.b, b.b), diff(a.a, b.a))))
        }
    }
    return worst
}

// MARK: - Helper

/// One slot rendered into a premultiplied sRGB buffer. Row 0 is the top of the image, matching the
/// top-left space `IconArtwork.draw(in:geometry:)` works in.
private struct Rendered {
    let px: Int
    private let pixels: [UInt8]

    init(geometry: IconGeometry) {
        px = geometry.px
        var buffer = [UInt8](repeating: 0, count: geometry.px * geometry.px * 4)
        let size = geometry.px
        buffer.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8,
                    bytesPerRow: size * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            IconArtwork.draw(in: ctx, geometry: geometry)
        }
        pixels = buffer
    }

    func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = (y * px + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    func alpha(_ x: Int, _ y: Int) -> UInt8 { pixel(x, y).a }

    func bbox(minimumAlpha: UInt8) -> (minX: Int, minY: Int, width: Int, height: Int) {
        var minX = px, minY = px, maxX = -1, maxY = -1
        for y in 0..<px {
            for x in 0..<px where alpha(x, y) >= minimumAlpha {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }
}
