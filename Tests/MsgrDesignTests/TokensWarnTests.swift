import MsgrDesign
import SwiftUI
import XCTest

extension TokensAppearanceTests {
    /// MSGR-27.8-IOS: the ticket's warn values (design/msgr/Main.dc.html `--warn*`), dark and light; `onWarn`, `warn1`
    /// and `warn2` are the same in both themes. The two-variant rows also join `adaptive`.
    static let warnFamily: [Variant] = [
        Variant("warn", MsgrColor.warn, light: 0xC81E28, dark: 0xFF6B6B),
        Variant("onWarn", MsgrColor.onWarn, light: 0xFFFFFF, dark: 0xFFFFFF),
        Variant("warnSoft", MsgrColor.warnSoft, light: 0xFDE3E4, dark: 0x3A1A1C),
        Variant("warnTint", MsgrColor.warnTint, light: 0xFDECEC, dark: 0x2A1517),
        Variant("warn1", MsgrColor.warn1, light: 0xDE2D35, dark: 0xDE2D35),
        Variant("warn2", MsgrColor.warn2, light: 0xB01820, dark: 0xB01820),
    ]
}

/// MSGR-27.8-IOS: the brighter red. The warn family is the ticket's values in both themes, the ONE warn fill fades
/// `warn1` → `warn2`, and (AC2) every text pair it is drawn in meets WCAG 4.5:1, computed from the resolved tokens.
final class TokensWarnTests: XCTestCase {
    private typealias Tokens = TokensAppearanceTests

    func testTheWarnFamilyIsTheTicketsBrighterRed() {
        for token in Tokens.warnFamily {
            XCTAssertEqual(Tokens.hex(token.color, .light), token.light, token.name)
            XCTAssertEqual(Tokens.hex(token.color, .dark), token.dark, token.name)
        }
    }

    /// Main.dc.html's `--warn-fade: linear-gradient(135deg, var(--warn-1) 0%, var(--warn-2) 100%)`.
    func testTheWarnFadeRunsFromWarn1TopLeadingToWarn2BottomTrailing() {
        XCTAssertEqual(MsgrColor.warnFade.start, MsgrColor.warn1)
        XCTAssertEqual(MsgrColor.warnFade.end, MsgrColor.warn2)
        XCTAssertNotEqual(MsgrColor.warnFade, MsgrColor.accentFade)
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(Tokens.hex(MsgrColor.warnFade.start, scheme), 0xDE2D35)
            XCTAssertEqual(Tokens.hex(MsgrColor.warnFade.end, scheme), 0xB01820)
        }
    }

    /// AC2: white text (`onWarn`) meets 4.5:1 on BOTH ends of the warn fade, and the flat `warn` (destructive text and
    /// icons) meets it on the theme background, the surfaces it is drawn on and the soft warn surfaces, in both themes.
    func testWhiteOnTheWarnFadeAndTheFlatWarnMeetFourAndAHalfToOneInBothThemes() {
        let pairs: [TokensAppearanceTests.Legibility] = [
            .init("onWarn/warn1", MsgrColor.onWarn, on: MsgrColor.warn1),
            .init("onWarn/warn2", MsgrColor.onWarn, on: MsgrColor.warn2),
            .init("warn/background", MsgrColor.warn, on: MsgrColor.background),
            .init("warn/surface", MsgrColor.warn, on: MsgrColor.surface),
            .init("warn/surface2 (folder menu card)", MsgrColor.warn, on: MsgrColor.surface2),
            .init("warn/warnSoft", MsgrColor.warn, on: MsgrColor.warnSoft),
            .init("warn/warnTint", MsgrColor.warn, on: MsgrColor.warnTint),
        ]
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(Tokens.hex(MsgrColor.onWarn, scheme), 0xFFFFFF, "onWarn is white in \(scheme)")
            for pair in pairs {
                let ratio = Tokens.contrast(Tokens.hex(pair.foreground, scheme), Tokens.hex(pair.background, scheme))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(pair.name) in \(scheme): \(ratio)")
            }
        }
    }
}
