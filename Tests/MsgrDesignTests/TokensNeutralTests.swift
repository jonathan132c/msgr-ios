import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.12-IOS: the neutral family (DesignSystem.dc.html `--neutral-1` / `--neutral-2` / `--neutral-fade`).
extension TokensAppearanceTests {
    /// DesignSystem.dc.html's theme root, both variants.
    static let neutralFamily: [Variant] = [
        Variant("neutral1", MsgrColor.neutral1, light: 0xFBFCF9, dark: 0x283036),
        Variant("neutral2", MsgrColor.neutral2, light: 0xE3E7DF, dark: 0x191F22),
    ]

    func testTheNeutralTonesAreTheDesignSystemsValues() {
        for token in Self.neutralFamily {
            XCTAssertEqual(Self.hex(token.color, .light), token.light, token.name)
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
    }

    /// The ONE neutral fill fades `neutral1` (top-leading) to `neutral2` (bottom-trailing), the accent fade's type.
    func testTheNeutralFadeRunsFromNeutral1TopLeadingToNeutral2BottomTrailing() {
        XCTAssertEqual(MsgrColor.neutralFade, MsgrAccentFade(start: MsgrColor.neutral1, end: MsgrColor.neutral2))
        XCTAssertNotEqual(MsgrColor.neutralFade, MsgrColor.accentFade)
    }

    /// AC3's token leg: a secondary control fades only while enabled; disabled it is its flat token.
    func testANeutralFillIsFlatWhileDisabled() {
        let fill = MsgrNeutralFill(disabled: MsgrColor.surface2)
        XCTAssertEqual(fill.fade, MsgrColor.neutralFade)
        XCTAssertEqual(fill.fill(isEnabled: true), .fade(MsgrColor.neutralFade))
        XCTAssertEqual(fill.fill(isEnabled: false), .flat(MsgrColor.surface2))
    }

    /// AC2: primary (`text`) and muted (`muted`) text meet WCAG 4.5:1 on BOTH ends of the neutral fade, in both
    /// themes — plus the accents the received bubble draws on it (links, the sender's name) and destructive text on a
    /// neutral secondary button.
    func testTextAndMutedTextMeetFourAndAHalfToOneOnBothNeutralTonesInBothThemes() {
        let pairs: [Legibility] = [
            Legibility("text/neutral1", MsgrColor.text, on: MsgrColor.neutral1),
            Legibility("text/neutral2", MsgrColor.text, on: MsgrColor.neutral2),
            Legibility("muted/neutral1", MsgrColor.muted, on: MsgrColor.neutral1),
            Legibility("muted/neutral2", MsgrColor.muted, on: MsgrColor.neutral2),
            Legibility("accent/neutral1", MsgrColor.accent, on: MsgrColor.neutral1),
            Legibility("accent/neutral2", MsgrColor.accent, on: MsgrColor.neutral2),
            // Block / Report on the request panel's buttons, Turn off on the backup screen.
            Legibility("warn/neutral1", MsgrColor.warn, on: MsgrColor.neutral1),
            Legibility("warn/neutral2", MsgrColor.warn, on: MsgrColor.neutral2),
        ]
        for scheme in [ColorScheme.light, .dark] {
            for pair in pairs {
                let ratio = Self.contrast(Self.hex(pair.foreground, scheme), Self.hex(pair.background, scheme))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(pair.name) in \(scheme): \(ratio)")
            }
        }
    }
}
