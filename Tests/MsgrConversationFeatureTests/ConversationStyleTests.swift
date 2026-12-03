@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// The deterministic leg of the screen criterion: the roles the ticket names resolve to the design's values
/// (design/msgr/Conversation.dc.html). The simulator leg (ConversationUITests) checks the rendered screen.
final class ConversationStyleTests: XCTestCase {
    private func assertColor(
        _ color: Color,
        _ hex: UInt32,
        opacity: Float = 1,
        _ role: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        let actual = [resolved.red, resolved.green, resolved.blue]
        for (channel, (want, got)) in zip(["red", "green", "blue"], zip(expected, actual)) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, "\(role) \(channel)", file: file, line: line)
        }
        XCTAssertEqual(resolved.opacity, opacity, accuracy: 0.001, "\(role) opacity", file: file, line: line)
    }

    /// WCAG 2.x contrast of two resolved, opaque colours.
    private func contrast(_ first: Color.Resolved, _ second: Color.Resolved) -> Double {
        func luminance(_ color: Color.Resolved) -> Double {
            let linear = [color.red, color.green, color.blue].map { channel -> Double in
                let value = Double(channel)
                return value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let (lighter, darker) = (max(luminance(first), luminance(second)), min(luminance(first), luminance(second)))
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// MSGR-27.1-IOS: a ghost control's held fill must differ from its host, in both themes. Dark `raised` equals
    /// `surface2`, so the blocked line's Unblock and the controls inside an incoming bubble (the voice speed chip, a
    /// file row, Retry) hold `surface2PressFill`; inside an outgoing bubble they hold `accentPressFill`.
    func testTheHeldFillShowsOnSurface2Hosts() {
        XCTAssertEqual(ConversationStyle.surface2PressFill, MsgrColor.border)
        assertColor(ConversationStyle.surface2PressFill, 0x2A3338, "surface2 press fill")
        XCTAssertEqual(ConversationStyle.bubblePressFill(outgoing: false), ConversationStyle.surface2PressFill)
        XCTAssertEqual(ConversationStyle.bubblePressFill(outgoing: true), MsgrColor.accentPressFill)
        for scheme in [ColorScheme.dark, .light] {
            let environment = MsgrAppearance.environment(scheme)
            let held = (ConversationStyle.bubblePressFill(outgoing: false) ?? MsgrColor.raised).resolve(in: environment)
            for (role, host) in [
                ("request panel", ConversationStyle.requestFill),
                ("incoming bubble start", ConversationStyle.incomingFill.start),
                ("incoming bubble end", ConversationStyle.incomingFill.end),
                ("surface2", MsgrColor.surface2), ("raised", MsgrColor.raised),
            ] {
                XCTAssertNotEqual(held, host.resolve(in: environment), "\(role) \(scheme)")
            }
            let outgoingHeld = (ConversationStyle.bubblePressFill(outgoing: true) ?? MsgrColor.raised)
                .resolve(in: environment)
            for (role, end) in [("accent1", MsgrColor.accent1), ("accent2", MsgrColor.accent2)] {
                XCTAssertNotEqual(outgoingHeld, end.resolve(in: environment), "outgoing \(role) \(scheme)")
            }
        }
    }

    /// MSGR-27.1-IOS: a held control inside an outgoing bubble keeps its `onAccent` label (and an `onAccentMuted` meta
    /// line) legible on the held fill, at least 4.5:1 in both themes. Dark `raised` under dark `onAccent` was ~1.15:1.
    func testTheOutgoingHeldFillKeepsOnAccentTextLegible() {
        for scheme in [ColorScheme.dark, .light] {
            let environment = MsgrAppearance.environment(scheme)
            let held = (ConversationStyle.bubblePressFill(outgoing: true) ?? MsgrColor.raised).resolve(in: environment)
            for (role, ink) in [
                ("outgoingText", ConversationStyle.outgoingText), ("outgoingStatus", ConversationStyle.outgoingStatus),
            ] {
                let ratio = contrast(held, ink.resolve(in: environment))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(role) on the outgoing held fill, \(scheme): \(ratio)")
            }
        }
    }

    /// MSGR-27.13-IOS AC2: a received bubble references the recv tokens — its own fade (`#4A5358` → `#3E464B` dark)
    /// with `recvMuted` meta text — never the neutral secondary-control fade of MSGR-27.12-IOS.
    func testIncomingBubblesAreTheRecvFadeWithRecvMutedTimes() {
        XCTAssertEqual(ConversationStyle.incomingFill, MsgrColor.recvFade)
        XCTAssertNotEqual(ConversationStyle.incomingFill, MsgrColor.neutralFade)
        XCTAssertEqual(ConversationStyle.incomingFill.start, MsgrColor.recv1)
        XCTAssertEqual(ConversationStyle.incomingFill.end, MsgrColor.recv2)
        XCTAssertEqual(ConversationStyle.incomingTime, MsgrColor.recvMuted)
        assertColor(ConversationStyle.incomingFill.start, 0x4A5358, "incomingFill start")
        assertColor(ConversationStyle.incomingFill.end, 0x3E464B, "incomingFill end")
        assertColor(ConversationStyle.incomingText, 0xEEF1EC, "incomingText")
        assertColor(ConversationStyle.incomingTime, 0xC3CCCB, "incomingTime")
    }

    /// MSGR-27.7-IOS: the sent bubble is the shared accent fade with `onAccent` text and an `onAccentMuted` status.
    func testOutgoingBubblesAreAccentWithOnAccentText() {
        XCTAssertEqual(ConversationStyle.outgoingFill, MsgrColor.accentFade)
        assertColor(ConversationStyle.outgoingFill.start, 0xFFFFFF, "outgoingFill start")
        assertColor(ConversationStyle.outgoingFill.end, 0xCDD3CF, "outgoingFill end")
        assertColor(ConversationStyle.outgoingText, 0x0F1315, "outgoingText")
        assertColor(ConversationStyle.outgoingStatus, 0x4A5358, "outgoingStatus")
        assertColor(ConversationStyle.quoteOnAccentFill, 0x0F1315, opacity: 0.06, "quoteOnAccentFill")
    }

    /// AC5's token leg: links, rings, the view-once outline and pins stay the FLAT accent —
    /// never the fade, which only fills surfaces.
    func testLinksRingsAndOutlinesStayTheFlatAccent() {
        for (role, color) in [
            ("incomingLink", ConversationStyle.incomingLink), ("viewOnceBorder", ConversationStyle.viewOnceBorder),
            ("reactionMineBorder", ConversationStyle.reactionMineBorder), ("pinnedIcon", ConversationStyle.pinnedIcon),
            ("senderName", ConversationStyle.senderName),
            ("accentTint", ConversationStyle.accentTint),
        ] {
            XCTAssertEqual(color, MsgrColor.accent, role)
            assertColor(color, 0xF2F4F1, role)
        }
    }

    func testSystemAndTypingRowsAreMuted() {
        assertColor(ConversationStyle.systemText, 0x9BA7A6, "systemText")
        assertColor(ConversationStyle.typingText, 0x9BA7A6, "typingText")
        XCTAssertEqual(ConversationStyle.systemSize, 13)
    }

    /// MSGR-4.17-IOS: the animated typing row's values (Conversation.dc.html `.typing-text` / `.typing-dot`): a
    /// `text` highlight band (35 % → 50 % → 65 %) sweeping over the muted 13 pt text, and three muted 4 pt dots 3 pt
    /// apart that rise 4 pt.
    func testTheTypingRowShimmerAndDotsMatchTheArtboard() {
        assertColor(ConversationStyle.typingHighlight, 0xEEF1EC, "typingHighlight")
        assertColor(ConversationStyle.typingDot, 0x9BA7A6, "typingDot")
        XCTAssertEqual(ConversationStyle.typingHighlightStart, 0.35)
        XCTAssertEqual(ConversationStyle.typingHighlightPeak, 0.5)
        XCTAssertEqual(ConversationStyle.typingHighlightEnd, 0.65)
        XCTAssertEqual(
            ConversationStyle.typingHighlightEnd - ConversationStyle.typingHighlightStart,
            0.3,
            accuracy: 1e-9,
            "the highlight band is about 30 % of the gradient"
        )
        XCTAssertEqual(ConversationStyle.typingDotSize, 4)
        XCTAssertEqual(ConversationStyle.typingDotGap, 3)
        XCTAssertEqual(ConversationStyle.typingDotLeadingInset, 1)
        XCTAssertEqual(ConversationStyle.typingDotRise, 4)
    }

    func testEveryControlIsAtLeast44PointsAndTheSendButtonIs44() {
        XCTAssertEqual(ConversationStyle.sendButtonSize, 44)
        XCTAssertGreaterThanOrEqual(ConversationStyle.minHitTarget, 44)
        XCTAssertEqual(ConversationStyle.sendFill, MsgrColor.accentFade)
        assertColor(ConversationStyle.fieldFill, 0x171C1F, "fieldFill")
        assertColor(ConversationStyle.attachmentFill, 0x171C1F, "attachmentFill")
    }

    /// MSGR-21.5-IOS: the new-messages pill is the accent fade (MSGR-27.7-IOS) with `onAccent` ink and 44 pt tall, all
    /// MsgrDesign tokens.
    func testTheNewMessagesPillIsAccentWithOnAccentInkAnd44PointsTall() {
        XCTAssertEqual(ConversationStyle.newMessagesFill, MsgrColor.accentFade)
        XCTAssertEqual(ConversationStyle.newMessagesText, MsgrColor.onAccent)
        assertColor(ConversationStyle.newMessagesText, 0x0F1315, "newMessagesText")
        XCTAssertEqual(ConversationStyle.newMessagesHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(MsgrMetric.minHitTarget, 44)
        XCTAssertEqual(ConversationStyle.newMessagesBottomPadding, ConversationStyle.messageSpacing)
    }

    /// MSGR-11.14-IOS: only a horizontally dominant rightward drag moves or quotes a bubble, so a diagonal scroll
    /// through the list never quotes.
    func testSwipeToQuoteNeedsAHorizontallyDominantRightwardDrag() {
        let distance = ConversationStyle.swipeToQuoteDistance
        XCTAssertTrue(SwipeToQuote.quotes(CGSize(width: 60, height: 10)))
        XCTAssertEqual(SwipeToQuote.offset(for: CGSize(width: 60, height: 10)), min(60, distance))

        XCTAssertFalse(SwipeToQuote.quotes(CGSize(width: 60, height: 80)), "a diagonal scroll quoted")
        XCTAssertEqual(SwipeToQuote.offset(for: CGSize(width: 60, height: 80)), 0, "a diagonal scroll moved the bubble")
        XCTAssertFalse(SwipeToQuote.quotes(CGSize(width: 60, height: -80)), "a diagonal upward scroll quoted")

        XCTAssertEqual(SwipeToQuote.offset(for: CGSize(width: -60, height: 0)), 0)
        XCTAssertFalse(SwipeToQuote.quotes(CGSize(width: -60, height: 0)))

        XCTAssertEqual(SwipeToQuote.offset(for: CGSize(width: 30, height: 0)), min(30, distance))
        XCTAssertFalse(SwipeToQuote.quotes(CGSize(width: 30, height: 0)), "a short drag quoted")
    }

    /// MSGR-5.5-IOS: the voice note and the view-once photo as the artboard draws them.
    func testTheVoiceNoteAndViewOnceMatchTheArtboard() {
        XCTAssertEqual(ConversationStyle.voicePlaySize, 44)
        XCTAssertEqual(ConversationStyle.voicePlayCornerRadius, 15)
        XCTAssertEqual(ConversationStyle.voicePlayFill, MsgrColor.accentFade)
        assertColor(ConversationStyle.voicePlayGlyph, 0x0F1315, "voicePlayGlyph")
        XCTAssertEqual(ConversationStyle.waveformBarWidth, 3)
        XCTAssertEqual(ConversationStyle.waveformBarGap, 3)
        XCTAssertEqual(ConversationStyle.waveformBarCornerRadius, 2)
        XCTAssertEqual(ConversationStyle.waveformMaxHeight, 28)
        // MSGR-27.7-IOS: the played bars are up to 28 pt tall, so they are filled with the fade, never flat accent.
        XCTAssertEqual(ConversationStyle.waveformPlayed, MsgrColor.accentFade)
        assertColor(ConversationStyle.waveformRest, 0x4A565B, "waveformRest")
        assertColor(ConversationStyle.voiceChipText, 0x9BA7A6, "voiceChipText")
        XCTAssertEqual(ConversationStyle.voiceChipSize, 13)
        XCTAssertEqual(ConversationStyle.viewOnceHeight, 48)
        assertColor(ConversationStyle.viewOnceBorder, 0xF2F4F1, "viewOnceBorder")
        XCTAssertEqual(VoiceWaveform.levels(nil).count, 24, "a waveform always draws 24 bars")
        XCTAssertEqual(VoiceWaveform.height(255), 28)
        XCTAssertEqual(VoiceWaveform.height(0), ConversationStyle.waveformMinHeight)
    }

    /// An outgoing bubble is the accent fade: its voice row must not draw the tile or the bars in the accent too; an
    /// incoming row keeps the artboard's colours (the tile now the fade, MSGR-27.7-IOS).
    func testTheVoiceRowStaysVisibleInAnOutgoingBubble() {
        let incoming = ConversationStyle.voicePalette(outgoing: false)
        XCTAssertEqual(incoming.playFill, .fade(MsgrColor.accentFade), "incoming playFill")
        assertColor(incoming.playGlyph, 0x0F1315, "incoming playGlyph")
        XCTAssertEqual(incoming.played, .fade(MsgrColor.accentFade), "incoming played")
        assertColor(incoming.rest, 0x4A565B, "incoming rest")

        let outgoing = ConversationStyle.voicePalette(outgoing: true)
        XCTAssertEqual(ConversationStyle.outgoingFill, MsgrColor.accentFade, "outgoingFill")
        XCTAssertEqual(outgoing.playFill, .flat(MsgrColor.onAccent), "outgoing playFill")
        assertColor(ConversationStyle.voicePlayFillOutgoing, 0x0F1315, "outgoing playFill")
        assertColor(outgoing.playGlyph, 0xFFFFFF, "outgoing playGlyph")
        XCTAssertEqual(outgoing.played, .flat(MsgrColor.onAccent), "outgoing played")
        assertColor(ConversationStyle.waveformPlayedOutgoing, 0x0F1315, "outgoing played")
        assertColor(outgoing.rest, 0x4A5358, "outgoing rest")
    }

    /// MSGR-5.11-IOS: links are underlined, `accent` on an incoming bubble and `onAccent` on the outgoing fade (an
    /// accent link on the accent fade would vanish).
    func testLinksStayVisibleOnBothBubbles() {
        assertColor(ConversationStyle.incomingLink, 0xF2F4F1, "incomingLink")
        assertColor(ConversationStyle.outgoingLink, 0x0F1315, "outgoingLink")
        assertColor(ConversationStyle.linkColor(outgoing: false), 0xF2F4F1, "linkColor incoming")
        assertColor(ConversationStyle.linkColor(outgoing: true), 0x0F1315, "linkColor outgoing")
        XCTAssertEqual(ConversationStyle.linkUnderline, .single)
    }

    /// MSGR-2.7-IOS: the blocked-send banner and the Verify screen map to MsgrDesign tokens; the digits are
    /// JetBrains Mono.
    func testSafetyNumberTokens() {
        assertColor(ConversationStyle.sendBlockedFill, 0x1F262A, "sendBlockedFill")
        assertColor(ConversationStyle.sendBlockedText, 0xFF6B6B, "sendBlockedText")
        XCTAssertGreaterThanOrEqual(ConversationStyle.sendBlockedMinHeight, ConversationStyle.minHitTarget)
        XCTAssertEqual(MsgrFont.monoMedium, "JetBrainsMono-Medium")
        XCTAssertEqual(SafetyNumberStyle.digitSize, 20)
        XCTAssertEqual(SafetyNumberStyle.qrSize, 200)
        XCTAssertGreaterThanOrEqual(SafetyNumberStyle.minHitTarget, 44)
        assertColor(SafetyNumberStyle.mismatchForeground, 0xFF6B6B, "mismatchForeground")
        XCTAssertEqual(SafetyNumberStyle.matchFill, MsgrColor.accentFade, "matchFill")
        XCTAssertEqual(SafetyNumberStyle.actionFill, MsgrColor.accentFade, "actionFill")
    }

    func testGeometryMatchesTheArtboardAndTheTicket() {
        XCTAssertEqual(ConversationStyle.headerHeight, 56)
        XCTAssertEqual(ConversationStyle.avatarSize, 36, "the ticket's 36 pt avatar")
        XCTAssertEqual(ConversationStyle.avatarCornerRadius, 13)
        XCTAssertEqual(ConversationStyle.bubbleMaxWidth, 280)
        XCTAssertEqual(ConversationStyle.bubbleCornerRadius, 20)
        XCTAssertEqual(ConversationStyle.bubbleTailRadius, 6)
        // MSGR-4.14-IOS: 10 pt is now the gap around deliberate structure (system rows, notices, the typing line),
        // unchanged; two adjacent bubbles sit about 3 pt apart.
        XCTAssertEqual(ConversationStyle.messageSpacing, 10)
        XCTAssertEqual(ConversationStyle.bubbleGap, 3, "MSGR-4.14-IOS's ~3 pt bubble gap")
        XCTAssertEqual(ConversationStyle.composerCornerRadius, 15)
        XCTAssertEqual(ConversationStyle.composerBottomPadding, 24)
        XCTAssertEqual(ConversationStyle.statusSize, 12)
    }

    /// MSGR-21.2-IOS (design/msgr/MessageMotion.dc.html `send-in` / `recv-in` / `typing-out`): a sent bubble starts
    /// in the composer field's own fill, ink and 15 pt radius and settles as the accent bubble; the distances are the
    /// keyframes'.
    func testTheMessageEntranceStartsAtTheComposerFieldAndSettlesAsTheBubble() {
        XCTAssertEqual(ConversationStyle.sendStartOffsetX, -56)
        XCTAssertEqual(ConversationStyle.sendStartOffsetY, 74)
        XCTAssertEqual(ConversationStyle.sendStartScaleX, 0.9)
        XCTAssertEqual(ConversationStyle.sendStartScaleY, 0.82)
        XCTAssertEqual(ConversationStyle.sendStartOpacity, 0.9)
        XCTAssertEqual(ConversationStyle.sendAnchor, .bottomTrailing)
        XCTAssertEqual(ConversationStyle.receiveStartOffsetY, 96)
        XCTAssertEqual(ConversationStyle.receiveStartScale, 0.94)
        XCTAssertEqual(ConversationStyle.receiveStartOpacity, 0)
        XCTAssertEqual(ConversationStyle.receiveAnchor, .bottomLeading)
        // The scales and opacities are MsgrDesign tokens (Tokens+Motion.swift), not literals in ConversationStyle.
        XCTAssertEqual(ConversationStyle.sendStartScaleX, MsgrMetric.messageSendStartScaleX)
        XCTAssertEqual(ConversationStyle.sendStartScaleY, MsgrMetric.messageSendStartScaleY)
        XCTAssertEqual(ConversationStyle.sendStartOpacity, MsgrMetric.messageSendStartOpacity)
        XCTAssertEqual(ConversationStyle.receiveStartScale, MsgrMetric.messageReceiveStartScale)
        XCTAssertEqual(ConversationStyle.receiveStartOpacity, MsgrMetric.messageReceiveStartOpacity)
        XCTAssertEqual(ConversationStyle.typingFadeRise, 6)
        XCTAssertEqual(ConversationStyle.sendStartCornerRadius, 15)
        assertColor(ConversationStyle.sendStartFill, 0x171C1F, "sendStartFill (the field's surface)")
        assertColor(ConversationStyle.sendStartInk, 0xEEF1EC, "sendStartInk (the field's text)")
        // MSGR-27.7-IOS: both tones of the fade cross-fade from the field's fill and land on the fade.
        assertColor(ConversationStyle.sendEntranceFill(progress: 0).start, 0x171C1F, "the start fill (top-leading)")
        assertColor(ConversationStyle.sendEntranceFill(progress: 0).end, 0x171C1F, "the start fill (bottom-trailing)")
        assertColor(ConversationStyle.sendEntranceFill(progress: 1).start, 0xFFFFFF, "the settled fill's accent1")
        assertColor(ConversationStyle.sendEntranceFill(progress: 1).end, 0xCDD3CF, "the settled fill's accent2")
        assertColor(ConversationStyle.sendEntranceInk(progress: 0), 0xEEF1EC, "the start ink")
        assertColor(ConversationStyle.sendEntranceInk(progress: 1), 0x0F1315, "the settled ink")
        let halfway = ConversationStyle.sendEntranceFill(progress: 0.5).end
            .resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertEqual(halfway.red, Float(0x17 + 0xCD) / 2 / 255, accuracy: 1e-6)
        XCTAssertEqual(halfway.green, Float(0x1C + 0xD3) / 2 / 255, accuracy: 1e-6)
        XCTAssertEqual(halfway.blue, Float(0x1F + 0xCF) / 2 / 255, accuracy: 1e-6)
        assertColor(ConversationStyle.sendEntranceFill(progress: -1).start, 0x171C1F, "the fill before start")
        assertColor(ConversationStyle.sendEntranceInk(progress: 2), 0x0F1315, "the ink after rest")
        XCTAssertEqual(ConversationStyle.sendEntranceCornerRadius(20, progress: 0), 15)
        XCTAssertEqual(ConversationStyle.sendEntranceCornerRadius(20, progress: 1), 20)
        XCTAssertEqual(ConversationStyle.sendEntranceCornerRadius(6, progress: 0.5), 10.5)
    }
}
