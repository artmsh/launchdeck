import CoreGraphics
import Foundation

/// Draws the LaunchDeck app icon: an ink bracket pair holding an emerald dot — `[ * ]`.
///
/// The mark is the app's SUBJECT, not any job's STATE: a service seated inside its
/// fully-qualified domain, which is true of every row the app can ever show. That is a deliberate
/// reading of the Unknown Rule. A static `.icns` cannot be repainted when an enumeration fails, so
/// an icon that depicts running/stopped would be a permanently frozen assertion — the Dock would
/// claim health while the app itself was honestly rendering "Unknown". It is also why a toggle
/// switch was rejected even though it is the most legible mark at 16 px: it asserts the on/off
/// model this app exists to deny.
///
/// CoreGraphics and Foundation only. No AppKit, no SwiftUI, no dependency on `LaunchDeckCore` —
/// `packaging/icon/make-icon.sh` compiles these three files with a bare `swiftc`.
public enum IconArtwork {

    // MARK: - Public entry points

    /// Renders one slot into a fresh sRGB bitmap. `nil` only when CoreGraphics refuses the
    /// context, which the caller must surface rather than skip: a missing slot is the defect this
    /// whole unit exists to fix.
    public static func makeImage(geometry: IconGeometry) -> CGImage? {
        guard let ctx = makeContext(px: geometry.px) else { return nil }
        draw(in: ctx, geometry: geometry)
        return ctx.makeImage()
    }

    /// Draws into a context whose user space is `geometry.px` square. The context is treated as
    /// top-left origin (y down), matching the way the geometry is written.
    public static func draw(in ctx: CGContext, geometry: IconGeometry) {
        let side = geometry.canvasSide
        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.translateBy(x: 0, y: CGFloat(side))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let tile = squirclePath(
            rect: geometry.tileRect,
            radius: geometry.cornerRadius,
            exponent: geometry.superellipseExponent)

        drawShadow(in: ctx, geometry: geometry, tile: tile)
        drawTile(in: ctx, geometry: geometry, tile: tile)
        drawRim(in: ctx, geometry: geometry, tile: tile)
        drawGlyph(in: ctx, geometry: geometry)

        ctx.restoreGState()
    }

    public static func makeContext(px: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: - Squircle

    /// Apple's continuous corner is a superellipse, not an arc. Sampled rather than expressed as
    /// Béziers because the sample count is a knob we can push until the fit error is below the
    /// 0.264 px RMSE at which Apple's own edges were measured.
    ///
    /// Corners are emitted as exact mirror images of one another so the rendered tile is
    /// symmetric to the last bit; `glyphIsCentredAndSymmetric()` depends on it.
    public static func squirclePath(
        rect: CGRect, radius: Double, exponent: Double, samplesPerCorner: Int = 96
    ) -> CGPath {
        let path = CGMutablePath()
        let x0 = Double(rect.minX), y0 = Double(rect.minY)
        let x1 = Double(rect.maxX), y1 = Double(rect.maxY)
        let r = min(radius, min(rect.width, rect.height) / 2)
        let e = 2.0 / exponent

        // One pair of offset tables, reused by all four corners with mirrored signs and reversed
        // indexing. Recomputing `cos(.pi / 2 - t)` for the mirrored corner instead would differ
        // from `sin(t)` by an ulp, which is enough to shift an antialiased edge by a whole 8-bit
        // level and break `glyphIsCentredAndSymmetric()`.
        var along = [Double](repeating: 0, count: samplesPerCorner + 1)
        var across = [Double](repeating: 0, count: samplesPerCorner + 1)
        for i in 0...samplesPerCorner {
            let t = Double(i) / Double(samplesPerCorner) * .pi / 2
            along[i] = pow(sin(t), e)
            across[i] = pow(cos(t), e)
        }
        let n = samplesPerCorner

        path.move(to: CGPoint(x: x0 + r, y: y0))
        path.addLine(to: CGPoint(x: x1 - r, y: y0))
        for i in 0...n {                                        // top-right
            path.addLine(to: CGPoint(x: x1 - r + r * along[i], y: y0 + r - r * across[i]))
        }
        path.addLine(to: CGPoint(x: x1, y: y1 - r))
        for i in 0...n {                                        // bottom-right
            path.addLine(to: CGPoint(x: x1 - r + r * across[i], y: y1 - r + r * along[i]))
        }
        path.addLine(to: CGPoint(x: x0 + r, y: y1))
        for i in stride(from: n, through: 0, by: -1) {          // bottom-left, mirrored
            path.addLine(to: CGPoint(x: x0 + r - r * across[i], y: y1 - r + r * along[i]))
        }
        path.addLine(to: CGPoint(x: x0, y: y0 + r))
        for i in stride(from: n, through: 0, by: -1) {          // top-left, mirrored
            path.addLine(to: CGPoint(x: x0 + r - r * along[i], y: y0 + r - r * across[i]))
        }
        path.closeSubpath()
        return path
    }

    // MARK: - Layers

    private static func drawShadow(in ctx: CGContext, geometry: IconGeometry, tile: CGPath) {
        guard geometry.drawsShadow else { return }
        guard let shadow = softImage(
            px: geometry.px, sigma: geometry.shadowBlurSigma,
            color: IconPalette.shadow, opacity: geometry.shadowOpacity,
            shape: { $0.addPath(tile); $0.fillPath() })
        else { return }
        // Positive y is DOWN in this flipped space, so this drops the shadow below the tile.
        drawTopLeftImage(
            shadow, in: ctx,
            rect: CGRect(
                x: 0, y: geometry.shadowOffsetY,
                width: geometry.canvasSide, height: geometry.canvasSide))
    }

    private static func drawTile(in ctx: CGContext, geometry: IconGeometry, tile: CGPath) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(
                colorsSpace: space,
                colors: [
                    IconPalette.canvasSoft.cgColor(), IconPalette.canvas.cgColor(),
                ] as CFArray,
                locations: [0, 1])
        else { return }
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: geometry.canvasSide),
            options: [])
        ctx.restoreGState()
    }

    private static func drawRim(in ctx: CGContext, geometry: IconGeometry, tile: CGPath) {
        guard geometry.drawsRim else { return }
        // Clip to the tile and stroke double width, so the rim sits entirely INSIDE the
        // silhouette. A centred stroke would push half its width past the alpha edge and fatten
        // the measured tile fraction back out.
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.addPath(tile)
        ctx.setLineWidth(CGFloat(geometry.rimWidth * 2))
        ctx.setStrokeColor(IconPalette.rim.cgColor(alpha: geometry.rimOpacity))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawGlyph(in ctx: CGContext, geometry: IconGeometry) {
        let metrics = GlyphMetrics(geometry: geometry)
        let centre = geometry.canvasSide / 2

        if geometry.drawsGlow {
            let r = metrics.dotRadius
            if let glow = softImage(
                px: geometry.px, sigma: r * 0.85,
                color: IconPalette.primary, opacity: geometry.glowOpacity,
                shape: {
                    $0.addEllipse(
                        in: CGRect(
                            x: centre - r * 1.05, y: centre - r * 1.05,
                            width: r * 2.1, height: r * 2.1))
                    $0.fillPath()
                })
            {
                drawTopLeftImage(
                    glow, in: ctx,
                    rect: CGRect(
                        x: 0, y: 0, width: geometry.canvasSide, height: geometry.canvasSide))
            }
        }

        let brackets = CGMutablePath()
        for sign in [-1.0, 1.0] {
            let outer = centre + sign * metrics.railOuterHalfWidth
            let inner = outer - sign * metrics.bracketStroke
            let serifEnd = outer - sign * metrics.serifLength
            let top = centre - metrics.bracketHalfHeight
            let bottom = centre + metrics.bracketHalfHeight
            addBar(brackets, x0: outer, x1: inner, y0: top, y1: bottom, radius: metrics.barRadius)
            addBar(
                brackets, x0: outer, x1: serifEnd, y0: top, y1: top + metrics.bracketStroke,
                radius: metrics.barRadius)
            addBar(
                brackets, x0: outer, x1: serifEnd, y0: bottom - metrics.bracketStroke, y1: bottom,
                radius: metrics.barRadius)
        }
        ctx.addPath(brackets)
        ctx.setFillColor(IconPalette.ink.cgColor())
        ctx.fillPath()

        ctx.setFillColor(IconPalette.primary.cgColor())
        ctx.fillEllipse(
            in: CGRect(
                x: centre - metrics.dotRadius, y: centre - metrics.dotRadius,
                width: metrics.dotRadius * 2, height: metrics.dotRadius * 2))
    }

    /// `CGContext.draw` orients an image along +y, which the top-left flip has pointed downward.
    /// Undoing the flip around the destination rect keeps a soft image the right way up.
    private static func drawTopLeftImage(_ image: CGImage, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rect.midY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: 0, y: -rect.midY)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    private static func addBar(
        _ path: CGMutablePath, x0: Double, x1: Double, y0: Double, y1: Double, radius: Double
    ) {
        let rect = CGRect(
            x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
        let r = min(radius, min(rect.width, rect.height) / 2)
        if r <= 0 {
            path.addRect(rect)
        } else {
            path.addRoundedRect(in: rect, cornerWidth: CGFloat(r), cornerHeight: CGFloat(r))
        }
    }

    // MARK: - Glyph metrics, quantised for the small slots

    /// The glyph's device-pixel geometry. Below 64 px every edge is snapped onto the pixel grid;
    /// see `IconGeometry.snapsGlyphToPixelGrid` for why that is load-bearing rather than a tweak.
    struct GlyphMetrics {
        let bracketStroke: Double
        let railOuterHalfWidth: Double
        let bracketHalfHeight: Double
        let serifLength: Double
        let dotRadius: Double
        let barRadius: Double

        init(geometry: IconGeometry) {
            if geometry.snapsGlyphToPixelGrid {
                bracketStroke = geometry.bracketStroke.rounded()
                railOuterHalfWidth = geometry.railOuterHalfWidth.rounded()
                bracketHalfHeight = geometry.bracketHalfHeight.rounded()
                serifLength = geometry.serifLength.rounded()
                // Rounding the RADIUS gives an even diameter, so a dot centred on the canvas'
                // middle — a pixel boundary at every slot size — lands on pixel boundaries on
                // both sides instead of straddling two half-lit columns.
                dotRadius = geometry.dotRadius.rounded()
                // Rounding a 2 px bar's corners only greys its ends.
                barRadius = 0
            } else {
                bracketStroke = geometry.bracketStroke
                railOuterHalfWidth = geometry.railOuterHalfWidth
                bracketHalfHeight = geometry.bracketHalfHeight
                serifLength = geometry.serifLength
                dotRadius = geometry.dotRadius
                barRadius = geometry.bracketStroke * 0.28
            }
        }

        /// Clear canvas between a rail's inner face and the dot, AS RENDERED.
        var innerGap: Double { (railOuterHalfWidth - bracketStroke) - dotRadius }
    }

    /// The clear canvas between a bracket rail and the dot AS RENDERED, i.e. after the small-size
    /// snapping. `IconGeometry.glyphInnerGap` is the ideal; this is what reaches the screen, and
    /// it is the one that has to stay at or above one device pixel.
    public static func renderedGlyphInnerGap(geometry: IconGeometry) -> Double {
        GlyphMetrics(geometry: geometry).innerGap
    }

    // MARK: - Soft shapes

    /// Renders `shape` into an 8-bit mask, blurs it with a real Gaussian, and tints it.
    ///
    /// `CGContext.setShadow` is deliberately not used: its blur parameter has no documented
    /// relationship to a standard deviation, so the measured sigma 13 could not be reproduced,
    /// and its implementation is free to change between macOS releases — which would break the
    /// byte-reproducibility that `make-icon.sh --check` relies on.
    static func softImage(
        px: Int, sigma: Double, color: IconColor, opacity: Double,
        shape: (CGContext) -> Void
    ) -> CGImage? {
        guard px > 0, sigma > 0 else { return nil }
        guard let mask = CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let base = mask.data
        else { return nil }
        mask.setFillColor(gray: 0, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: px, height: px))
        mask.setShouldAntialias(true)
        mask.translateBy(x: 0, y: CGFloat(px))
        mask.scaleBy(x: 1, y: -1)
        mask.setFillColor(gray: 1, alpha: 1)
        shape(mask)

        let rowBytes = mask.bytesPerRow
        let raw = base.bindMemory(to: UInt8.self, capacity: rowBytes * px)
        var values = [Int](repeating: 0, count: px * px)
        for y in 0..<px {
            for x in 0..<px {
                values[y * px + x] = Int(raw[y * rowBytes + x])
            }
        }
        gaussianBlur(&values, width: px, height: px, sigma: sigma)

        var pixels = [UInt8](repeating: 0, count: px * px * 4)
        let r = color.red, g = color.green, b = color.blue
        for i in 0..<(px * px) {
            let a = min(max(Double(values[i]) / 255.0 * opacity, 0), 1)
            // Premultiplied, because the destination context is premultipliedLast.
            pixels[i * 4 + 0] = UInt8((r * a * 255).rounded())
            pixels[i * 4 + 1] = UInt8((g * a * 255).rounded())
            pixels[i * 4 + 2] = UInt8((b * a * 255).rounded())
            pixels[i * 4 + 3] = UInt8((a * 255).rounded())
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData)
        else { return nil }
        return CGImage(
            width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Three successive box blurs, which is the standard O(1)-per-pixel approximation of a
    /// Gaussian and is accurate to well under an 8-bit level for a soft shadow.
    ///
    /// A direct convolution was written first and rejected on measurement, not taste: the 1024 px
    /// glow needs a 491-tap kernel, which is ~1e9 multiply-adds and takes minutes in an
    /// unoptimised test build. Accelerate would also solve it, but a hand-written pass is
    /// identical wherever `swiftc` runs it, and byte-reproducibility is what `make-icon.sh
    /// --check` rests on.
    ///
    /// Deliberately INTEGER. A sliding window accumulated in `Double` sums the two halves of a
    /// symmetric image in different orders and lands 2/255 apart, which shows up as a visibly
    /// lopsided glow under `glyphIsCentredAndSymmetric()`. Integer addition is exact, so the
    /// result is bit-symmetric.
    static func gaussianBlur(_ values: inout [Int], width: Int, height: Int, sigma: Double) {
        guard sigma > 0, width > 0, height > 0 else { return }
        var scratch = [Int](repeating: 0, count: width * height)
        for radius in boxRadii(sigma: sigma, passes: 3) {
            guard radius > 0 else { continue }
            boxBlurHorizontal(values, into: &scratch, width: width, height: height, radius: radius)
            boxBlurVertical(scratch, into: &values, width: width, height: height, radius: radius)
        }
    }

    /// Box widths whose three-fold convolution has the requested standard deviation
    /// (Kovesi, "Fast Almost-Gaussian Filtering").
    private static func boxRadii(sigma: Double, passes: Int) -> [Int] {
        let ideal = (12 * sigma * sigma / Double(passes) + 1).squareRoot()
        var lower = Int(ideal)
        if lower % 2 == 0 { lower -= 1 }
        lower = max(lower, 1)
        let upper = lower + 2
        let cut =
            (12 * sigma * sigma - Double(passes * lower * lower) - Double(4 * passes * lower)
                - Double(3 * passes)) / Double(-4 * lower - 4)
        let switchover = Int(cut.rounded())
        return (0..<passes).map { ($0 < switchover ? lower : upper) / 2 }
    }

    private static func boxBlurHorizontal(
        _ source: [Int], into destination: inout [Int], width: Int, height: Int, radius: Int
    ) {
        let span = radius * 2 + 1
        for y in 0..<height {
            let row = y * width
            var sum = source[row] * (radius + 1)
            for x in 1...radius { sum += source[row + min(x, width - 1)] }
            for x in 0..<width {
                destination[row + x] = (2 * sum + span) / (2 * span)
                sum += source[row + min(x + radius + 1, width - 1)]
                sum -= source[row + max(x - radius, 0)]
            }
        }
    }

    private static func boxBlurVertical(
        _ source: [Int], into destination: inout [Int], width: Int, height: Int, radius: Int
    ) {
        let span = radius * 2 + 1
        for x in 0..<width {
            var sum = source[x] * (radius + 1)
            for y in 1...radius { sum += source[min(y, height - 1) * width + x] }
            for y in 0..<height {
                destination[y * width + x] = (2 * sum + span) / (2 * span)
                sum += source[min(y + radius + 1, height - 1) * width + x]
                sum -= source[max(y - radius, 0) * width + x]
            }
        }
    }
}
