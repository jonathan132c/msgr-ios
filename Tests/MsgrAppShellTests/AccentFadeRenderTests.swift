import Foundation
@testable import MsgrAppShell
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-27.7-IOS AC1 / AC5: the story composer's Post button, a sent message bubble and an unread badge are DRAWN with
/// the shared accent fade (design/msgr/DesignSystem.dc.html `--accent-fade`) in both themes, measured in the rendered
/// pixels: inside the top-leading corner the fill is the theme's `accent1` (mixed toward `accent2` by exactly the
/// share a 135° gradient reaches there), inside the bottom-trailing corner `accent2`, and the two differ the right way
/// round — a flat fill fails all three. Every expected colour is the token as the same pipeline draws it
/// (`AccentRender.swatch`), since the offscreen rasterizer does not return a token's exact hex. The sent bubble's body
/// text renders in `onAccent`, its timestamp in `onAccentMuted`, and an incoming link stays the FLAT accent.
/// MSGR-27.13-IOS AC1: the fade is the monochrome pair (dark `#FFFFFF` → `#CDD3CF` under `#0F1315`, light `#2E3539` →
/// `#0B0F11` under `#FFFFFF`), and a primary filled button and a sent bubble draw that SAME token pair. Each fill is
/// found as a solid area of the theme's fade tones (`accentFillBounds`).
@MainActor
final class AccentFadeRenderTests: XCTestCase {
    private static let schemes: [ColorScheme] = [.light, .dark]

    // MARK: MSGR-27.13-IOS AC1 — the monochrome pair on a primary button and a sent bubble

    func testTheFadeAndItsInkAreTheMonochromeHexesInBothThemes() {
        // Per theme: the fade's start, its end, and the label ink on it.
        let expected: [ColorScheme: [String]] = [
            .dark: ["#FFFFFF", "#CDD3CF", "#0F1315"], .light: ["#2E3539", "#0B0F11", "#FFFFFF"],
        ]
        for (scheme, hexes) in expected {
            let drawn = [MsgrColor.accentFade.start, MsgrColor.accentFade.end, MsgrColor.onAccent]
            XCTAssertEqual(drawn.map { SampledColor($0, scheme).description }, hexes, "\(scheme)")
        }
    }

    func testThePrimaryButtonAndTheSentBubbleShareTheOneAccentFadeTokenPair() {
        XCTAssertEqual(PrimaryButton.enabledFill, MsgrColor.accentFade)
        XCTAssertEqual(ConversationStyle.outgoingFill, MsgrColor.accentFade)
        XCTAssertEqual(PrimaryButton.enabledFill, ConversationStyle.outgoingFill)
    }

    func testThePrimaryButtonFadesUnderAnOnAccentLabel() throws {
        let button = PrimaryButton(title: "Continue", identifier: "primary", isEnabled: true) {}
        let size = CGSize(width: 350, height: 44)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(button, size: size, scheme: scheme)
            let fill = try XCTUnwrap(
                render.accentFillBounds(in: CGRect(origin: .zero, size: size)), "no primary button drawn (\(scheme))"
            )
            try assertFade(render, in: fill, radius: fill.height / 2, "primary button", scheme)
            let label = CGRect(x: fill.midX - 50, y: fill.minY + 8, width: 100, height: fill.height - 16)
            try AccentRender.assertSample(
                render.ink(in: label, on: MsgrColor.accent1, MsgrColor.accent2), is: MsgrColor.onAccent, scheme,
                "primary button label"
            )
        }
    }

    // MARK: AC1 — the three components

    func testTheUnreadBadgeFadesFromAccent1TopLeadingToAccent2BottomTrailing() throws {
        let presenter = ChatRowPresenter(
            now: Date(timeIntervalSince1970: 1_791_385_200),
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX")
        )
        let row = presenter.row(for: Self.unreadEntry)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(
                ConversationRowView(row: row, folders: [], onOpen: {}, onAssign: { _ in }),
                size: CGSize(width: 390, height: ChatListStyle.rowHeight),
                scheme: scheme
            )
            // The badge sits on the preview line, trailing; the unread time above it and the avatar are elsewhere.
            let region = CGRect(x: 220, y: 31, width: 170, height: ChatListStyle.rowHeight - 31)
            let badge = try XCTUnwrap(render.accentFillBounds(in: region), "no badge drawn (\(scheme))")
            try assertFade(render, in: badge, radius: badge.height / 2, "unread badge", scheme)
        }
    }

    func testTheSentBubbleFadesAndCarriesOnAccentTextAndAnOnAccentMutedTimestamp() throws {
        for scheme in Self.schemes {
            let render = try AccentRender.draw(
                bubble(Self.sentRow), size: CGSize(width: 390, height: 120), scheme: scheme
            )
            let fill = try XCTUnwrap(
                render.accentFillBounds(in: CGRect(x: 0, y: 0, width: 390, height: 120)),
                "no sent bubble drawn (\(scheme))"
            )
            try assertFade(render, in: fill, radius: ConversationStyle.bubbleCornerRadius, "sent bubble", scheme)

            // AC1 / AC5: the body's glyph core (the pixel farthest from the fade: dark ink in dark, white in light) is
            // `onAccent`, the status line's `onAccentMuted` — sampled only inside the fill's padding, clear of its
            // rounded corners.
            let inner = fill.insetBy(dx: ConversationStyle.outgoingPadding + ConversationStyle.outgoingTextInset, dy: 0)
            let body = CGRect(
                x: inner.minX, y: fill.minY + ConversationStyle.outgoingPadding,
                width: inner.width, height: fill.height / 2 - ConversationStyle.outgoingPadding
            )
            let status = CGRect(
                x: inner.minX,
                y: fill.maxY - ConversationStyle.outgoingBottomPadding - ConversationStyle.statusSize - 4,
                width: inner.width, height: ConversationStyle.statusSize + 4
            )
            let accent1 = MsgrColor.accent1
            let accent2 = MsgrColor.accent2
            try AccentRender.assertSample(
                render.ink(in: body, on: accent1, accent2), is: MsgrColor.onAccent, scheme, "sent body text"
            )
            try AccentRender.assertSample(
                render.ink(in: status, on: accent1, accent2),
                is: MsgrColor.onAccentMuted,
                scheme,
                "sent timestamp"
            )
        }
    }

    func testThePostButtonFadesFromAccent1TopLeadingToAccent2BottomTrailing() throws {
        let model = StoryComposerModel(seams: StoryComposeSeams(post: { _ in }, groups: { [] })) {}
        _ = model.updateText("First story")
        XCTAssertTrue(model.canPost, "Post is drawn dimmed without text")
        let size = CGSize(width: 390, height: 844)
        for scheme in Self.schemes {
            let render = try AccentRender.draw(StoryComposerView(model: model), size: size, scheme: scheme)
            // Post is the footer's trailing control, below the canvas, swatches and Send to card.
            let region = CGRect(x: size.width / 2, y: size.height - 140, width: size.width / 2, height: 140)
            let post = try XCTUnwrap(render.accentFillBounds(in: region), "no Post button drawn (\(scheme))")
            try assertFade(render, in: post, radius: StoryComposerStyle.Metric.postRadius, "Post", scheme)
        }
    }

    // MARK: AC5 — what stays the flat accent

    func testAnIncomingLinkStaysTheFlatAccent() throws {
        for scheme in Self.schemes {
            let render = try AccentRender.draw(
                bubble(Self.linkRow), size: CGSize(width: 390, height: 120), scheme: scheme
            )
            // The link's glyph core: the pixel farthest from the received bubble's recv fade.
            let link = try render.ink(
                in: CGRect(x: 0, y: 0, width: 280, height: 60), on: MsgrColor.recv1, MsgrColor.recv2
            )
            try AccentRender.assertSample(link, is: MsgrColor.accent, scheme, "incoming link")
        }
    }

    // MARK: Fixtures

    private static let unreadEntry = ChatListEntry(
        id: "c", kind: .direct, title: "Mara Okafor", unreadCount: 2, pinned: false, folderID: nil,
        lastMessageAt: nil, latestBody: "Call me when you're free", draft: nil, isMuted: false, isBlocked: false
    )

    private static let sentRow = ConversationRow(
        id: "sent", kind: .outgoing, text: "Yes, reading it now.", caption: "14:02 · Read", quoteAuthor: nil,
        quoteText: nil, action: nil, isSafetyNumberChange: false
    )

    private static let linkRow = ConversationRow(
        id: "link", kind: .incoming, text: "https://msgr.app/design", caption: "14:01", quoteAuthor: nil,
        quoteText: nil, action: nil, isSafetyNumberChange: false
    )

    /// One row of the message list exactly as the screen draws it, over a model that is never started.
    private func bubble(_ row: ConversationRow) -> some View {
        let model = ConversationModel(
            conversationID: "fixture",
            makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
            messaging: NoopConversationMessaging()
        )
        return MessageBubbleView(row: row, model: model, onQuote: {})
            .padding(.horizontal, MsgrMetric.messageListHorizontalPadding)
    }

    // MARK: Assertions

    /// Inside `fill`'s top-leading and bottom-trailing corners (on the diagonal, just inside a corner of `radius`): the
    /// 135° fade's colour there, each nearer its own end tone than the other.
    private func assertFade(
        _ render: AccentRender,
        in fill: CGRect,
        radius: CGFloat,
        _ what: String,
        _ scheme: ColorScheme,
        line: UInt = #line
    ) throws {
        let accent1 = try AccentRender.swatch(MsgrColor.accent1, scheme)
        let accent2 = try AccentRender.swatch(MsgrColor.accent2, scheme)
        let inset = radius * (1 - 1 / 2.squareRoot()) + 1.5
        // A linear gradient from (0, 0) to (w, h) reaches (d, d) at d(w + h) / (w² + h²) of the way.
        let share = Double(inset * (fill.width + fill.height) / (fill.width * fill.width + fill.height * fill.height))
        let topLeading = try XCTUnwrap(
            render.rgb(at: CGPoint(x: fill.minX + inset, y: fill.minY + inset)), what, line: line
        )
        let bottomTrailing = try XCTUnwrap(
            render.rgb(at: CGPoint(x: fill.maxX - inset, y: fill.maxY - inset)), what, line: line
        )
        let label = "\(what) in \(scheme)"
        let expectedStart = accent1.mixed(with: accent2, share: share)
        let expectedEnd = accent1.mixed(with: accent2, share: 1 - share)
        XCTAssertLessThan(
            topLeading.distance(to: expectedStart), AccentRender.tolerance,
            "\(label): top-leading \(topLeading), want ~\(expectedStart) (accent1 \(accent1))", line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: expectedEnd), AccentRender.tolerance,
            "\(label): bottom-trailing \(bottomTrailing), want ~\(expectedEnd) (accent2 \(accent2))", line: line
        )
        XCTAssertLessThan(
            topLeading.distance(to: accent1), topLeading.distance(to: accent2),
            "\(label): the top-leading corner is not the accent1 end", line: line
        )
        XCTAssertLessThan(
            bottomTrailing.distance(to: accent2), bottomTrailing.distance(to: accent1),
            "\(label): the bottom-trailing corner is not the accent2 end", line: line
        )
    }
}
