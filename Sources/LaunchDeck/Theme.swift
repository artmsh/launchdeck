import AppKit
import LaunchDeckCore
import SwiftUI

/// The app target's entire design vocabulary.
///
/// This is the ONLY file under `Sources/LaunchDeck/` that may contain a colour value, a font size,
/// a radius or a spacing constant. Every view consumes `Theme.*`. Two greps enforce it (see
/// `README.md` › Appearance), and the reason is not tidiness: a status colour scattered across
/// fourteen views is a status colour nobody can verify, in an app whose whole product is a status
/// colour you can trust.
///
/// THE ONE-EMERALD RULE. The brand emerald is referenced from exactly one place in this
/// target — the `.running` branch of `statusColor(_:)` below. Not the sidebar, not Save, not link
/// text, not the status-bar checkmark, not a switch, not the caret. The sidebar, the list and the
/// detail pane are on screen at the same instant; a second emerald anywhere destroys the one signal
/// this app sells.
enum Theme {

    // MARK: - Surfaces

    static let canvas = Color(DesignTokens.canvas)
    static let canvasSoft = Color(DesignTokens.canvasSoft)
    static let hairline = Color(DesignTokens.hairline)
    static let selection = Color(DesignTokens.selection)

    // MARK: - Brand

    /// Callable from `statusColor(_:)` and nowhere else. `primarySoft`/`primaryDeep`/`onPrimary`
    /// exist in `DesignTokens` for the app icon and are deliberately not surfaced here at all.
    static let primary = Color(DesignTokens.primary)

    // MARK: - Text

    static let inkStrong = Color(DesignTokens.inkStrong)
    static let ink = Color(DesignTokens.ink)
    static let body = Color(DesignTokens.body)
    /// Measured 6.19:1 on canvas — AA at every size, AAA at none. Use at ≥13 pt only; every
    /// caption-grade role takes `body` instead. `DesignTokenTests` pins that measurement.
    static let mute = Color(DesignTokens.mute)
    static let codeInk = Color(DesignTokens.codeInk)

    // MARK: - Semantic aliases

    /// Deliberately not emerald. The symbol carries "this went well"; the colour does not have to,
    /// and if it did there would be two greens on screen meaning different things.
    static let success = ink
    static let warning = Color(DesignTokens.statusStopped)
    static let failure = Color(DesignTokens.statusBlocked)

    // MARK: - Health

    /// Total. `.running` is spelled out because that call site IS the One-Emerald Rule; the rest go
    /// through the palette by `ServiceHealth.rawValue`, so a new state gets a colour by adding a
    /// token rather than by editing a switch in a view.
    ///
    /// A miss falls back to `mute` — dull, never a confident colour, never a crash.
    /// `DesignTokenTests.everyHealthResolvesToAStatusToken` proves the miss unreachable.
    static func statusColor(_ health: ServiceHealth) -> Color {
        if health == .running { return Theme.primary }
        guard let token = DesignTokens.statusToken(named: health.rawValue) else { return mute }
        return Color(token)
    }

    static func symbol(_ health: ServiceHealth) -> String { health.symbolName }

    // MARK: - Type

    /// Built on macOS text styles, not fixed point sizes, so the app still scales with the
    /// accessibility text size. `DESIGN.md`'s Inter is dropped for SF on purpose: SF Symbols are
    /// metrically designed against SF, and every `Label`, health badge and toolbar glyph in this app
    /// would sit on a subtly wrong baseline against a bundled webfont.
    static let displaySm = Font.system(.title2).weight(.semibold)
    static let displayXs = Font.system(.title3).weight(.semibold)
    static let bodyMd = Font.system(.body)
    static let bodySm = Font.system(.callout)
    static let bodySmStrong = Font.system(.callout).weight(.semibold)
    static let caption = Font.system(.caption)
    static let captionStrong = Font.system(.caption).weight(.medium)
    static let code = Font.system(.callout, design: .monospaced)
    static let codeSmall = Font.system(.caption, design: .monospaced)
    /// `DESIGN.md`'s mono 550 has no SF equivalent; `.medium` is the nearest.
    static let codeStrong = Font.system(.callout, design: .monospaced).weight(.medium)
    static let eyebrow = Font.system(.caption).weight(.semibold)
    /// `DESIGN.md` 0.18em; at the macOS caption size that is ~2 pt.
    static let eyebrowTracking: CGFloat = 2.0

    // MARK: - Metrics

    /// Verbatim from `DESIGN.md`'s spacing scale.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        static let xxxxl: CGFloat = 40
    }

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let pill: CGFloat = 9999
    }

    static let hairlineWidth: CGFloat = 1
    /// The health glyph's reserved column. Fixed so names align down the list whatever the symbol.
    static let badgeWidth: CGFloat = 18
    /// The definition/log editors. Below this a monospaced document is unreadable in a split view.
    static let editorMinHeight: CGFloat = 220

    // MARK: - Appearance

    /// Forced dark, unconditionally. See `README.md` › Appearance for why there is no light palette
    /// and no runtime toggle.
    static let forcesDarkAppearance = true

    /// Applied in `AppDelegate.applicationDidFinishLaunching`, not on a SwiftUI view, because it has
    /// to reach the AppKit-drawn chrome — titlebar, menu-bar menus, sheets, `NSTextView`,
    /// `NSSegmentedControl` — that `.preferredColorScheme` does not authoritatively own.
    ///
    /// `NSApp.appearance` is process-scoped, so the `osascript … with administrator privileges`
    /// prompt is untouched: it is drawn by SecurityAgent in another process. That is the correct
    /// outcome. An app that restyled its own authorization prompt would be teaching users to trust
    /// a look instead of a system dialog.
    @MainActor
    static func applyAppAppearance() {
        guard forcesDarkAppearance else { return }
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}

extension Color {
    /// sRGB, explicitly: the tokens are measured against #101010 in sRGB and a device-RGB
    /// reinterpretation would move every contrast ratio the tests assert.
    init(_ token: DesignToken) {
        self.init(.sRGB, red: token.red, green: token.green, blue: token.blue, opacity: 1)
    }
}

// MARK: - Modifiers

extension View {
    /// A scrolling surface on the void-black canvas. This trades away the sidebar's vibrancy
    /// material — the window stops being translucent over the desktop — which is a deliberate loss
    /// for a design language with no materials in it.
    func themedCanvas() -> some View {
        scrollContentBackground(.hidden).background(Theme.canvas)
    }

    /// The raised surface: log tails, editors, code blocks.
    func themedSurface() -> some View {
        scrollContentBackground(.hidden).background(Theme.canvasSoft)
    }

    /// `DESIGN.md` `card-feature`: hairline rectangles, no shadows and no fills. The brand's
    /// primary chrome is precision, not depth.
    func card(padding: CGFloat = Theme.Space.lg) -> some View {
        self.padding(padding)
            .background(Theme.canvas, in: .rect(cornerRadius: Theme.Radius.md))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth)
            }
    }

    /// `DESIGN.md` `code-mockup`.
    func codeBlock(padding: CGFloat = Theme.Space.md) -> some View {
        font(Theme.codeSmall)
            .foregroundStyle(Theme.codeInk)
            .textSelection(.enabled)
            .padding(padding)
            .background(Theme.canvasSoft, in: .rect(cornerRadius: Theme.Radius.md))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth)
            }
    }

    /// `DESIGN.md` `code-inline-chip`. For a path, a service target, a plist key — anything the
    /// user might paste into a terminal.
    func codeChip() -> some View {
        font(Theme.codeSmall)
            .foregroundStyle(Theme.codeInk)
            .textSelection(.enabled)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xxs)
            .background(Theme.canvasSoft, in: .rect(cornerRadius: Theme.Radius.sm))
    }

    /// Mono-caps section label. The one piece of decoration in the language.
    func eyebrow() -> some View {
        textCase(.uppercase)
            .font(Theme.eyebrow)
            .tracking(Theme.eyebrowTracking)
            .foregroundStyle(Theme.mute)
    }

    /// `DESIGN.md` `button-pill-tag`. Carries the literal `UNKNOWN` word beside the honest-unknown
    /// glyph, because colour cannot say "we do not know".
    func pillTag(tint: Color = Theme.body) -> some View {
        font(Theme.captionStrong)
            .foregroundStyle(tint)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xxs)
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.pill)
                    .strokeBorder(tint.opacity(0.55), lineWidth: Theme.hairlineWidth)
            }
    }

    /// `DESIGN.md` `text-input`. `.roundedBorder` cannot be tokenised, so plain fields get their
    /// chrome here instead.
    func themedFieldBackground() -> some View {
        padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xs)
            .background(Theme.canvasSoft, in: .rect(cornerRadius: Theme.Radius.sm))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth)
            }
    }
}

/// A 1 px rule in `Theme.hairline`, replacing every `Divider()`: the language rules with hairlines,
/// not with system separators whose colour is drawn from a material this app no longer has.
struct HairlineRule: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(
                width: axis == .vertical ? Theme.hairlineWidth : nil,
                height: axis == .horizontal ? Theme.hairlineWidth : nil)
    }
}

// MARK: - Button styles

/// `DESIGN.md` `button-outline-on-dark`, and the default for every non-destructive button.
///
/// There is deliberately NO emerald-filled primary style. A green "Save and reload" sitting beside
/// "Unload" reads as *this one is safe* — and on a system-domain job that button costs an admin
/// prompt and a bootout/bootstrap cycle with no retry.
struct OutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.bodySm)
            .foregroundStyle(isEnabled ? Theme.ink : Theme.mute)
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.xs)
            .background(
                configuration.isPressed ? Theme.canvasSoft : Theme.canvas,
                in: .rect(cornerRadius: Theme.Radius.sm)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .strokeBorder(
                        Theme.hairline.opacity(isEnabled ? 1 : 0.5),
                        lineWidth: Theme.hairlineWidth)
            }
            .contentShape(.rect(cornerRadius: Theme.Radius.sm))
    }
}

/// `DESIGN.md` `button-ghost`, recoloured to ink. Used where `.buttonStyle(.link)` was, so an
/// inline action is not system blue — the one accent colour on screen has to stay the status dot.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.bodySm)
            .foregroundStyle(
                isEnabled ? (configuration.isPressed ? Theme.mute : Theme.ink) : Theme.mute
            )
            .contentShape(.rect)
    }
}
