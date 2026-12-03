import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.13-IOS: the received-bubble family (`--recv-1` / `--recv-2` / `--recv-muted`) and AC3's contrast matrix,
/// every ratio computed from the committed token values in both themes.
extension TokensAppearanceTests {
    /// The ticket's values, both variants.
    static let recvFamily: [Variant] = [
        Variant("recv1", MsgrColor.recv1, light: 0xE4E8E1, dark: 0x4A5358),
        Variant("recv2", MsgrColor.recv2, light: 0xD5DAD3, dark: 0x3E464B),
        Variant("recvMuted", MsgrColor.recvMuted, light: 0x4A5451, dark: 0xC3CCCB),
    ]

    func testTheRecvTonesAreTheTicketsValues() {
        for token in Self.recvFamily {
            XCTAssertEqual(Self.hex(token.color, .light), token.light, token.name)
            XCTAssertEqual(Self.hex(token.color, .dark), token.dark, token.name)
        }
    }

    /// The received-bubble fill fades `recv1` (top-leading) to `recv2` (bottom-trailing), and is its own fade — never
    /// the neutral secondary-control fade nor the accent fade.
    func testTheRecvFadeRunsFromRecv1ToRecv2AndIsNotTheNeutralFade() {
        XCTAssertEqual(MsgrColor.recvFade, MsgrAccentFade(start: MsgrColor.recv1, end: MsgrColor.recv2))
        XCTAssertNotEqual(MsgrColor.recvFade, MsgrColor.neutralFade)
        XCTAssertNotEqual(MsgrColor.recvFade, MsgrColor.accentFade)
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertNotEqual(Self.hex(MsgrColor.recv1, scheme), Self.hex(MsgrColor.neutral1, scheme), "\(scheme)")
            XCTAssertNotEqual(Self.hex(MsgrColor.recv2, scheme), Self.hex(MsgrColor.neutral2, scheme), "\(scheme)")
        }
    }

    /// AC3: each pair is its own assertion, per theme, with the computed ratio in the message.
    func testTheAccentAndRecvContrastMatrixHoldsInBothThemes() {
        let matrix: [(Legibility, Double)] = [
            (Legibility("onAccent/accent1", MsgrColor.onAccent, on: MsgrColor.accent1), 12),
            (Legibility("onAccent/accent2", MsgrColor.onAccent, on: MsgrColor.accent2), 12),
            (Legibility("onAccentMuted/accent1", MsgrColor.onAccentMuted, on: MsgrColor.accent1), 4.5),
            (Legibility("onAccentMuted/accent2", MsgrColor.onAccentMuted, on: MsgrColor.accent2), 4.5),
            (Legibility("recvMuted/recv1", MsgrColor.recvMuted, on: MsgrColor.recv1), 4.5),
            (Legibility("recvMuted/recv2", MsgrColor.recvMuted, on: MsgrColor.recv2), 4.5),
            (Legibility("accent/background", MsgrColor.accent, on: MsgrColor.background), 4.5),
            (Legibility("text/recv1", MsgrColor.text, on: MsgrColor.recv1), 4.5),
            (Legibility("text/recv2", MsgrColor.text, on: MsgrColor.recv2), 4.5),
        ]
        for scheme in [ColorScheme.light, .dark] {
            for (pair, floor) in matrix {
                let ratio = Self.contrast(Self.hex(pair.foreground, scheme), Self.hex(pair.background, scheme))
                XCTAssertGreaterThanOrEqual(ratio, floor, "\(pair.name) in \(scheme): \(ratio) < \(floor)")
            }
        }
    }

    /// The received bubble's other inks keep 4.5:1 on both recv tones: the incoming link and a group sender's name are
    /// the flat `accent`.
    func testTheFlatAccentStaysLegibleOnBothRecvTones() {
        for scheme in [ColorScheme.light, .dark] {
            for (name, tone) in [("recv1", MsgrColor.recv1), ("recv2", MsgrColor.recv2)] {
                let ratio = Self.contrast(Self.hex(MsgrColor.accent, scheme), Self.hex(tone, scheme))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "accent/\(name) in \(scheme): \(ratio)")
            }
        }
    }
}
