import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-25.4-IOS: the palette has a light and a dark variant, resolved by the environment's color scheme; the dark
/// variant is exactly the pre-ticket (dark-only) palette, the deliberate dark stages never change, and the light
/// variant keeps text legible and controls visible.
final class TokensAppearanceTests: XCTestCase {
    /// The pre-fix red: with the static dark-only palette, both appearances resolved `0x0F1315`.
    func testBackgroundResolvesDifferentlyUnderLightAndDarkTraits() {
        let light = MsgrColor.background.resolve(in: MsgrAppearance.environment(.light))
        let dark = MsgrColor.background.resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertNotEqual(Self.hex(light), Self.hex(dark), "background must have a light variant")
    }

    /// Dark mode is unchanged: every adaptive token resolves to its pre-ticket hex under the dark appearance.
    func testDarkAppearanceResolvesTheLegacyPalette() {
        for token in Self.adaptive {
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
        XCTAssertEqual(Self.opacity(MsgrColor.quoteOnAccent, .dark), 0.12, accuracy: 0.01)
        XCTAssertEqual(Self.opacity(MsgrColor.chipRing, .dark), 0.45, accuracy: 0.01)
        XCTAssertEqual(Self.hex(MsgrColor.chipRing, .dark), 0xC8F169)
    }

    /// Light mode really is light: every adaptive token resolves to its light hex, which differs from the dark one.
    func testLightAppearanceResolvesTheLightPalette() {
        for token in Self.adaptive {
            XCTAssertEqual(Self.hex(token.color, .light), token.light, token.name)
            XCTAssertNotEqual(token.light, token.dark, token.name)
        }
        XCTAssertGreaterThan(Self.luminance(Self.hex(MsgrColor.background, .light)), 0.5)
        XCTAssertLessThan(Self.luminance(Self.hex(MsgrColor.background, .dark)), 0.1)
    }

    /// The call screen's and the story viewer's dark stages, and the scrims, resolve identically in both appearances.
    func testAlwaysDarkTokensIgnoreTheAppearance() {
        let invariant: [String: Color] = [
            "callBackground": MsgrColor.callBackground, "callCaption": MsgrColor.callCaption,
            "storyStage": MsgrColor.storyStage, "storyChrome": MsgrColor.storyChrome,
            "scrim": MsgrColor.scrim, "menuScrim": MsgrColor.menuScrim,
        ]
        for (name, color) in invariant {
            XCTAssertEqual(Self.hex(color, .light), Self.hex(color, .dark), name)
            XCTAssertEqual(Self.opacity(color, .light), Self.opacity(color, .dark), accuracy: 0.001, name)
        }
        XCTAssertEqual(Self.hex(MsgrColor.callBackground, .light), 0x0A0D0E)
    }

    /// Text stays legible in light mode: WCAG contrast of at least 4.5:1 for every text foreground against the
    /// surfaces it is drawn on (controls: `testLightPaletteKeepsControlsVisible`).
    func testLightPaletteKeepsTextLegible() {
        let pairs: [Legibility] = [
            Legibility("text/background", MsgrColor.text, on: MsgrColor.background),
            Legibility("text/surface", MsgrColor.text, on: MsgrColor.surface),
            Legibility("text/surface2", MsgrColor.text, on: MsgrColor.surface2),
            Legibility("muted/background", MsgrColor.muted, on: MsgrColor.background),
            Legibility("muted/surface2", MsgrColor.muted, on: MsgrColor.surface2),
            Legibility("accent/background", MsgrColor.accent, on: MsgrColor.background),
            Legibility("accent/surface2", MsgrColor.accent, on: MsgrColor.surface2),
            Legibility("onAccent/accent", MsgrColor.onAccent, on: MsgrColor.accent),
            Legibility("onAccentMuted/accent", MsgrColor.onAccentMuted, on: MsgrColor.accent),
            Legibility("warn/background", MsgrColor.warn, on: MsgrColor.background),
            Legibility("warn/warnSurface", MsgrColor.warn, on: MsgrColor.warnSurface),
            Legibility("warn/dangerSurface", MsgrColor.warn, on: MsgrColor.dangerSurface),
            Legibility("onWarn/warn", MsgrColor.onWarn, on: MsgrColor.warn),
            Legibility("text/timerSelectedFill", MsgrColor.text, on: MsgrColor.timerSelectedFill),
        ] + MsgrColor.avatarTints.enumerated().map { index, tint in
            Legibility("avatarTint\(index)", tint.foreground, on: tint.background)
        }
        for pair in pairs {
            let ratio = Self.contrast(Self.hex(pair.foreground, .light), Self.hex(pair.background, .light))
            XCTAssertGreaterThanOrEqual(ratio, 4.5, pair.name)
        }
    }

    /// MSGR-11.190-IOS: non-text controls stay visible in light mode — WCAG 1.4.11's 3:1 for UI components against
    /// every surface they are drawn on: the unplayed waveform (incoming bubble, `surface2`), the Timer / Add members /
    /// Stories rings (`surface`, `background`) and the folder / in-app banner drag handles (`surface`). Red against the
    /// MSGR-25.4-IOS light hexes (about 1.65:1 and 2.2:1).
    func testLightPaletteKeepsControlsVisible() {
        let controls: [String: Color] = [
            "waveformRest": MsgrColor.waveformRest,
            "timerInactiveRing": MsgrColor.timerInactiveRing,
            "reorderHandle": MsgrColor.reorderHandle,
        ]
        let surfaces: [String: Color] = [
            "background": MsgrColor.background, "surface": MsgrColor.surface, "surface2": MsgrColor.surface2,
        ]
        for (control, color) in controls {
            for (surface, fill) in surfaces {
                let ratio = Self.contrast(Self.hex(color, .light), Self.hex(fill, .light))
                XCTAssertGreaterThanOrEqual(ratio, 3, "\(control)/\(surface)")
            }
        }
    }

    /// The outgoing bubble's quote block and link-preview card lay the translucent `quoteOnAccent` over `accent`; the
    /// quote text (`onAccent`) and the preview host (`onAccentMuted`) drawn on that blend stay legible in light mode.
    func testLightQuoteOnAccentFillKeepsTextLegible() {
        let fill = Self.composite(MsgrColor.quoteOnAccent, over: MsgrColor.accent, .light)
        let foregrounds: [String: Color] = ["onAccent": MsgrColor.onAccent, "onAccentMuted": MsgrColor.onAccentMuted]
        for (name, foreground) in foregrounds {
            let ratio = Self.contrast(Self.hex(foreground, .light), fill)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name)/quoteOnAccent over accent")
        }
    }

    /// Interpolated motion colors (MSGR-21.2-IOS) stay adaptive: the cross-fade's endpoints are each appearance's.
    func testInterpolationFollowsTheAppearance() {
        let start = MsgrColor.surface.msgrInterpolated(to: MsgrColor.accent, progress: 0)
        let end = MsgrColor.surface.msgrInterpolated(to: MsgrColor.accent, progress: 1)
        XCTAssertEqual(Self.hex(start, .dark), 0x171C1F)
        XCTAssertEqual(Self.hex(end, .dark), 0xC8F169)
        XCTAssertEqual(Self.hex(start, .light), 0xFFFFFF)
        XCTAssertEqual(Self.hex(end, .light), 0x3F6B0A)
    }

    // MARK: Helpers

    /// An adaptive token and its expected light / dark hexes.
    struct Variant {
        let name: String
        let color: Color
        let light: UInt32
        let dark: UInt32

        init(_ name: String, _ color: Color, light: UInt32, dark: UInt32) {
            self.name = name
            self.color = color
            self.light = light
            self.dark = dark
        }
    }

    /// A foreground drawn on a background, which must stay legible.
    struct Legibility {
        let name: String
        let foreground: Color
        let background: Color

        init(_ name: String, _ foreground: Color, on background: Color) {
            self.name = name
            self.foreground = foreground
            self.background = background
        }
    }

    static let adaptive: [Variant] = [
        Variant("background", MsgrColor.background, light: 0xF6F7F4, dark: 0x0F1315),
        Variant("surface", MsgrColor.surface, light: 0xFFFFFF, dark: 0x171C1F),
        Variant("surface2", MsgrColor.surface2, light: 0xEBEEE9, dark: 0x1F262A),
        Variant("border", MsgrColor.border, light: 0xD5DBD6, dark: 0x2A3338),
        Variant("text", MsgrColor.text, light: 0x0F1315, dark: 0xEEF1EC),
        Variant("muted", MsgrColor.muted, light: 0x5C6767, dark: 0x9BA7A6),
        Variant("accent", MsgrColor.accent, light: 0x3F6B0A, dark: 0xC8F169),
        Variant("onAccent", MsgrColor.onAccent, light: 0xFFFFFF, dark: 0x111A00),
        Variant("warn", MsgrColor.warn, light: 0xB23B1A, dark: 0xFFB199),
        Variant("onAccentMuted", MsgrColor.onAccentMuted, light: 0xD8E8BC, dark: 0x2E3D0A),
        Variant("waveformRest", MsgrColor.waveformRest, light: 0x7A8585, dark: 0x4A565B),
        Variant("warnSurface", MsgrColor.warnSurface, light: 0xFBE6DE, dark: 0x2A1A14),
        Variant("timerSelectedFill", MsgrColor.timerSelectedFill, light: 0xE3EED3, dark: 0x1F2A14),
        Variant("timerInactiveRing", MsgrColor.timerInactiveRing, light: 0x7A8585, dark: 0x4A565B),
        Variant("dangerSurface", MsgrColor.dangerSurface, light: 0xF8DACF, dark: 0x3A1F18),
        Variant("onWarn", MsgrColor.onWarn, light: 0xFFFFFF, dark: 0x2A120A),
        Variant("reorderHandle", MsgrColor.reorderHandle, light: 0x7A8585, dark: 0x4A565B),
    ]

    static func hex(_ color: Color, _ scheme: ColorScheme) -> UInt32 {
        hex(color.resolve(in: MsgrAppearance.environment(scheme)))
    }

    static func opacity(_ color: Color, _ scheme: ColorScheme) -> Float {
        color.resolve(in: MsgrAppearance.environment(scheme)).opacity
    }

    /// The opaque sRGB hex of a translucent `overlay` drawn over an opaque `base` (source-over).
    static func composite(_ overlay: Color, over base: Color, _ scheme: ColorScheme) -> UInt32 {
        let top = overlay.resolve(in: MsgrAppearance.environment(scheme))
        let bottom = base.resolve(in: MsgrAppearance.environment(scheme))
        let alpha = top.opacity
        return hex(Color.Resolved(
            red: top.red * alpha + bottom.red * (1 - alpha),
            green: top.green * alpha + bottom.green * (1 - alpha),
            blue: top.blue * alpha + bottom.blue * (1 - alpha)
        ))
    }

    static func hex(_ resolved: Color.Resolved) -> UInt32 {
        func channel(_ value: Float) -> UInt32 {
            UInt32((min(max(value, 0), 1) * 255).rounded())
        }
        return channel(resolved.red) << 16 | channel(resolved.green) << 8 | channel(resolved.blue)
    }

    /// WCAG 2 relative luminance of an sRGB hex.
    static func luminance(_ hex: UInt32) -> Double {
        func linear(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }

    static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let lighter = max(luminance(first), luminance(second))
        let darker = min(luminance(first), luminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }
}
