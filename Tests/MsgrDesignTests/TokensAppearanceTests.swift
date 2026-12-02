import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-25.4-IOS: the palette has a light and a dark variant, resolved by the environment's color scheme; the dark
/// variant is exactly the pre-ticket (dark-only) palette, the deliberate dark stages never change, and the light
/// variant keeps text and controls legible.
final class TokensAppearanceTests: XCTestCase {
    /// The pre-fix red: with the static dark-only palette, both appearances resolved `0x0F1315`.
    func testBackgroundResolvesDifferentlyUnderLightAndDarkTraits() {
        let light = MsgrColor.background.resolve(in: MsgrAppearance.environment(.light))
        let dark = MsgrColor.background.resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertNotEqual(Self.hex(light), Self.hex(dark), "background must have a light variant")
    }

    func testRaisedPressFillMatchesTheDesignInBothAppearances() {
        XCTAssertEqual(Self.hex(MsgrColor.raised, .light), 0xE9ECE6)
        XCTAssertEqual(Self.hex(MsgrColor.raised, .dark), 0x1F262A)
    }

    /// MSGR-27.1-IOS: the one held fill for `surface2` hosts differs from `surface2` and `raised` in both themes.
    func testSurface2PressFillShowsOnSurface2() {
        for scheme in [ColorScheme.light, .dark] {
            let fill = Self.hex(MsgrColor.surface2PressFill, scheme)
            XCTAssertNotEqual(fill, Self.hex(MsgrColor.surface2, scheme))
            XCTAssertNotEqual(fill, Self.hex(MsgrColor.raised, scheme))
        }
    }

    /// MSGR-27.1-IOS: the held fill on the accent fade keeps `onAccent` and `onAccentMuted` at least 4.5:1.
    func testAccentPressFillKeepsOnAccentLegible() {
        XCTAssertEqual(Self.hex(MsgrColor.accentPressFill, .light), 0xE9ECE6)
        XCTAssertEqual(Self.hex(MsgrColor.accentPressFill, .dark), 0x7DBDF8)
        for (fill, inks) in [(0xE9ECE6 as UInt32, [0x04213D as UInt32, 0x0E2A47]), (0x7DBDF8, [0x061A2E, 0x0E2A47])] {
            for ink in inks {
                XCTAssertGreaterThanOrEqual(Self.contrast(fill, ink), 4.5, String(format: "%06X on %06X", ink, fill))
            }
        }
    }

    /// Dark mode is unchanged: every adaptive token resolves to its pre-ticket hex under the dark appearance.
    func testDarkAppearanceResolvesTheLegacyPalette() {
        for token in Self.adaptive {
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
        XCTAssertEqual(Self.opacity(MsgrColor.quoteOnAccent, .dark), 0.16, accuracy: 0.01)
        XCTAssertEqual(Self.opacity(MsgrColor.chipRing, .dark), 0.45, accuracy: 0.01)
        XCTAssertEqual(Self.hex(MsgrColor.chipRing, .dark), 0x7DBDF8)
        for token in Self.accentFamily {
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
    }

    /// MSGR-27.7-IOS: the blue accent family is DesignSystem.dc.html's theme root, both variants; `onAccentMuted` is
    /// the one token the design gives the same value in both themes.
    func testTheAccentFamilyIsTheDesignSystemsBlue() {
        for token in Self.accentFamily {
            XCTAssertEqual(Self.hex(token.color, .light), token.light, token.name)
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
        XCTAssertEqual(Self.hex(MsgrColor.chipRing, .light), 0x185A98)
        XCTAssertEqual(Self.opacity(MsgrColor.chipRing, .light), 0.45, accuracy: 0.01)
        XCTAssertEqual(Self.hex(MsgrColor.timerSelectedFill, .dark), Self.hex(MsgrColor.accentSoft, .dark))
        XCTAssertEqual(Self.hex(MsgrColor.timerSelectedFill, .light), Self.hex(MsgrColor.accentSoft, .light))
    }

    /// MSGR-27.7-IOS: the ONE accent fill fades `accent1` (top-leading) to `accent2` (bottom-trailing).
    func testTheAccentFadeRunsFromAccent1TopLeadingToAccent2BottomTrailing() {
        let fade = MsgrColor.accentFade
        XCTAssertEqual(fade.start, MsgrColor.accent1)
        XCTAssertEqual(fade.end, MsgrColor.accent2)
        XCTAssertEqual(fade, MsgrAccentFade())
        let halfway = fade.interpolated(from: MsgrColor.surface, progress: 0.5)
        let settled = fade.interpolated(from: MsgrColor.surface, progress: 1)
        XCTAssertEqual(Self.hex(settled.start, .dark), 0xA3D1FA)
        XCTAssertEqual(Self.hex(settled.end, .light), 0x4C99E6)
        XCTAssertEqual(Self.hex(fade.interpolated(from: MsgrColor.surface, progress: 0).end, .dark), 0x171C1F)
        XCTAssertNotEqual(Self.hex(halfway.start, .dark), Self.hex(settled.start, .dark))
    }

    /// AC2: text (`onAccent`) and meta text (`onAccentMuted`) on the fade meet WCAG 4.5:1 at BOTH of its ends, and the
    /// flat `accent` (text, links, rings) meets it on the theme background — in both themes.
    func testOnAccentTextAndTheFlatAccentMeetFourAndAHalfToOneInBothThemes() {
        let pairs: [Legibility] = [
            Legibility("onAccent/accent1", MsgrColor.onAccent, on: MsgrColor.accent1),
            Legibility("onAccent/accent2", MsgrColor.onAccent, on: MsgrColor.accent2),
            Legibility("onAccentMuted/accent1", MsgrColor.onAccentMuted, on: MsgrColor.accent1),
            Legibility("onAccentMuted/accent2", MsgrColor.onAccentMuted, on: MsgrColor.accent2),
            Legibility("accent/background", MsgrColor.accent, on: MsgrColor.background),
        ]
        for scheme in [ColorScheme.light, .dark] {
            for pair in pairs {
                let ratio = Self.contrast(Self.hex(pair.foreground, scheme), Self.hex(pair.background, scheme))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(pair.name) in \(scheme)")
            }
        }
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

    /// Text and controls stay legible in light mode: WCAG contrast of at least 4.5:1 for every foreground against
    /// the surfaces it is drawn on.
    func testLightPaletteKeepsTextLegible() {
        let pairs: [Legibility] = [
            Legibility("text/background", MsgrColor.text, on: MsgrColor.background),
            Legibility("text/surface", MsgrColor.text, on: MsgrColor.surface),
            Legibility("text/surface2", MsgrColor.text, on: MsgrColor.surface2),
            Legibility("muted/background", MsgrColor.muted, on: MsgrColor.background),
            Legibility("muted/surface2", MsgrColor.muted, on: MsgrColor.surface2),
            Legibility("accent/background", MsgrColor.accent, on: MsgrColor.background),
            Legibility("accent/surface2", MsgrColor.accent, on: MsgrColor.surface2),
            Legibility("onAccent/accent1", MsgrColor.onAccent, on: MsgrColor.accent1),
            Legibility("onAccent/accent2", MsgrColor.onAccent, on: MsgrColor.accent2),
            Legibility("onAccentMuted/accent2", MsgrColor.onAccentMuted, on: MsgrColor.accent2),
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

    func testLightControlsMeetFourAndAHalfToOneOnTheirDrawnSurfaces() {
        let viewedRing = MsgrColor.timerInactiveRing.opacity(MsgrStoryMetric.viewedOpacity)
        let pairs: [Legibility] = [
            Legibility("Incoming voice waveform", MsgrColor.waveformRest, on: MsgrColor.surface2),
            Legibility("Timer row radio", MsgrColor.timerInactiveRing, on: MsgrColor.surface),
            Legibility("Story audience radio", MsgrColor.timerInactiveRing, on: MsgrColor.surface),
            Legibility("Story list editor radio", MsgrColor.timerInactiveRing, on: MsgrColor.surface),
            Legibility("Add Members checkbox", MsgrColor.timerInactiveRing, on: MsgrColor.background),
            Legibility("My Story avatar ring", MsgrColor.timerInactiveRing, on: MsgrColor.surface),
            Legibility("Viewed story avatar ring", viewedRing, on: MsgrColor.background),
            Legibility("Chat folder reorder handle", MsgrColor.reorderHandle, on: MsgrColor.surface),
            Legibility("In-app banner handle", MsgrColor.reorderHandle, on: MsgrColor.surface),
        ]
        for pair in pairs {
            let foreground = Self.composite(pair.foreground, over: pair.background, .light)
            let background = Self.hex(pair.background, .light)
            XCTAssertGreaterThanOrEqual(Self.contrast(foreground, background), 4.5, pair.name)
        }
    }

    /// The outgoing bubble's quote block and link-preview card lay the translucent `quoteOnAccent` over the accent
    /// fade; the quote text (`onAccent`) and the preview host (`onAccentMuted`) drawn on that blend stay legible at
    /// both ends of the fade (MSGR-27.7-IOS), in light mode and in dark.
    func testLightQuoteOnAccentFillKeepsTextLegible() {
        let foregrounds: [String: Color] = ["onAccent": MsgrColor.onAccent, "onAccentMuted": MsgrColor.onAccentMuted]
        for scheme in [ColorScheme.light, .dark] {
            for (end, base) in [("accent1", MsgrColor.accent1), ("accent2", MsgrColor.accent2)] {
                let fill = Self.composite(MsgrColor.quoteOnAccent, over: base, scheme)
                for (name, foreground) in foregrounds {
                    let ratio = Self.contrast(Self.hex(foreground, scheme), fill)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name)/quoteOnAccent over \(end) in \(scheme)")
                }
            }
        }
    }

    /// Interpolated motion colors (MSGR-21.2-IOS) stay adaptive: the cross-fade's endpoints are each appearance's.
    func testInterpolationFollowsTheAppearance() {
        let start = MsgrColor.surface.msgrInterpolated(to: MsgrColor.accent, progress: 0)
        let end = MsgrColor.surface.msgrInterpolated(to: MsgrColor.accent, progress: 1)
        XCTAssertEqual(Self.hex(start, .dark), 0x171C1F)
        XCTAssertEqual(Self.hex(end, .dark), 0x7DBDF8)
        XCTAssertEqual(Self.hex(start, .light), 0xFFFFFF)
        XCTAssertEqual(Self.hex(end, .light), 0x185A98)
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
        Variant("warn", MsgrColor.warn, light: 0xB23B1A, dark: 0xFFB199),
        Variant("waveformRest", MsgrColor.waveformRest, light: 0x5C6767, dark: 0x4A565B),
        Variant("warnSurface", MsgrColor.warnSurface, light: 0xFBE6DE, dark: 0x2A1A14),
        Variant("timerSelectedFill", MsgrColor.timerSelectedFill, light: 0xE1EFFC, dark: 0x14263A),
        Variant("timerInactiveRing", MsgrColor.timerInactiveRing, light: 0x465152, dark: 0x4A565B),
        Variant("dangerSurface", MsgrColor.dangerSurface, light: 0xF8DACF, dark: 0x3A1F18),
        Variant("onWarn", MsgrColor.onWarn, light: 0xFFFFFF, dark: 0x2A120A),
        Variant("reorderHandle", MsgrColor.reorderHandle, light: 0x5C6767, dark: 0x4A565B),
    ]

    /// MSGR-27.7-IOS: DesignSystem.dc.html's `--accent*` / `--on-accent*` custom properties, dark and light.
    static let accentFamily: [Variant] = [
        Variant("accent", MsgrColor.accent, light: 0x185A98, dark: 0x7DBDF8),
        Variant("accent1", MsgrColor.accent1, light: 0x8CC4F7, dark: 0xA3D1FA),
        Variant("accent2", MsgrColor.accent2, light: 0x4C99E6, dark: 0x509BE6),
        Variant("onAccent", MsgrColor.onAccent, light: 0x04213D, dark: 0x061A2E),
        Variant("onAccentMuted", MsgrColor.onAccentMuted, light: 0x0E2A47, dark: 0x0E2A47),
        Variant("accentSoft", MsgrColor.accentSoft, light: 0xE1EFFC, dark: 0x14263A),
        Variant("accentHover", MsgrColor.accentHover, light: 0x154F86, dark: 0xC4E4FF),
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
