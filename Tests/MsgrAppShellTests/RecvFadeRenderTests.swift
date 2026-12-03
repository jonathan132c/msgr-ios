import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-27.13-IOS AC2: a received message bubble is DRAWN with its own recv fade — dark `#4A5358` → `#3E464B`, light
/// `#E4E8E1` → `#D5DAD3` — and its timestamp in `recvMuted` (dark `#C3CCCB`, light `#4A5451`), in both themes, measured
/// in the rendered pixels (the bubble on the always-black stage, `NeutralRender`; every expected colour the token as
/// the same pipeline draws it). The former neutral fade fails: its tones are not the recv ones in either theme.
@MainActor
final class RecvFadeRenderTests: XCTestCase {
    func testTheRecvTokensAreTheTicketsHexesInBothThemes() {
        // Per theme: the bubble fade's start, its end, and the timestamp ink.
        let expected: [ColorScheme: [String]] = [
            .dark: ["#4A5358", "#3E464B", "#C3CCCB"], .light: ["#E4E8E1", "#D5DAD3", "#4A5451"],
        ]
        for (scheme, hexes) in expected {
            let fill = ConversationStyle.incomingFill
            let drawn = [fill.start, fill.end, ConversationStyle.incomingTime]
            XCTAssertEqual(drawn.map { SampledColor($0, scheme).description }, hexes, "\(scheme)")
        }
    }

    func testAReceivedBubbleFadesFromRecv1ToRecv2UnderARecvMutedTimestamp() throws {
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(
                Self.bubble(Self.receivedRow), size: CGSize(width: 390, height: 120), scheme: scheme
            )
            let fill = try NeutralRender.componentBounds(render)
            try NeutralRender.assertFade(
                render, in: fill, radius: ConversationStyle.bubbleCornerRadius,
                from: MsgrColor.recv1, to: MsgrColor.recv2, "received bubble", scheme
            )

            // The timestamp sits at the bubble's bottom-trailing corner, inside its padding: its glyph core (the pixel
            // farthest from the recv fade there) is `recvMuted`.
            let time = AccentRender.fittingSize(Text(Self.receivedRow.caption).font(ConversationStyle.statusFont))
            let box = CGRect(
                x: fill.maxX - ConversationStyle.incomingHorizontalPadding - time.width,
                y: fill.maxY - ConversationStyle.incomingVerticalPadding - time.height,
                width: time.width, height: time.height
            )
            try AccentRender.assertSample(
                render.ink(in: box, on: MsgrColor.recv1, MsgrColor.recv2), is: MsgrColor.recvMuted, scheme,
                "received timestamp"
            )
        }
    }

    /// The pre-ticket neutral fade is not what a received bubble draws: its corner tones differ from the recv ones.
    func testTheReceivedBubbleIsNotTheNeutralFade() throws {
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(
                Self.bubble(Self.receivedRow), size: CGSize(width: 390, height: 120), scheme: scheme
            )
            let fill = try NeutralRender.componentBounds(render)
            let corners = try NeutralRender.corners(render, in: fill, radius: ConversationStyle.bubbleCornerRadius)
            let neutral = try AccentRender.swatch(MsgrColor.neutral1, scheme)
                .mixed(with: AccentRender.swatch(MsgrColor.neutral2, scheme), share: corners.share)
            XCTAssertGreaterThan(
                corners.topLeading.distance(to: neutral), NeutralRender.tolerance,
                "the received bubble still draws the neutral fade in \(scheme): \(corners.topLeading)"
            )
        }
    }

    // MARK: Fixtures

    private static let receivedRow = ConversationRow(
        id: "received", kind: .incoming, text: "Did the draft agreement come through?", caption: "13:58",
        quoteAuthor: nil, quoteText: nil, action: nil, isSafetyNumberChange: false
    )

    /// One row of the message list exactly as the screen draws it, over a model that is never started.
    private static func bubble(_ row: ConversationRow) -> some View {
        let model = ConversationModel(
            conversationID: "fixture",
            makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
            messaging: NoopConversationMessaging()
        )
        return MessageBubbleView(row: row, model: model, onQuote: {})
    }
}
