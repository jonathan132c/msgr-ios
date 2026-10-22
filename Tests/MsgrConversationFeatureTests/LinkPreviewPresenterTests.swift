import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import XCTest

/// MSGR-5.13-IOS: how a stored card is drawn — hostname, inert title / description, the thumbnail only once stored,
/// nothing for a url that cannot be opened — its VoiceOver label, and the style tokens it reuses.
final class LinkPreviewPresenterTests: XCTestCase {
    private func descriptor(
        url: String = "https://www.News.example/a?b=1",
        title: String? = "Headline",
        thumbnail: AttachmentState? = nil
    ) -> LinkPreviewDescriptor {
        LinkPreviewDescriptor(
            url: url,
            title: title,
            description: "Summary",
            thumbnail: thumbnail.map {
                AttachmentDescriptor(
                    position: 0,
                    contentType: "image/jpeg",
                    fileName: nil,
                    size: 1,
                    durationMs: nil,
                    width: 64,
                    height: 48,
                    viewOnce: false,
                    state: $0,
                    waveform: nil
                )
            }
        )
    }

    func testACardShowsHostnameTitleAndDescription() throws {
        let card = try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor()))
        XCTAssertEqual(card.hostname, "news.example")
        XCTAssertEqual(card.title, "Headline")
        XCTAssertEqual(card.description, "Summary")
        XCTAssertEqual(card.url.absoluteString, "https://www.News.example/a?b=1", "the persisted url is opened as is")
        XCTAssertEqual(card.label, "Link preview: Headline, news.example")
        XCTAssertNil(card.thumbnailPosition)
    }

    func testPlainTitleIsNotInterpretedAsHTMLAgainWhenPresented() throws {
        let title = "<vector> guide &amp;"
        let card = try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor(title: title)))
        XCTAssertEqual(card.title, title)
        XCTAssertEqual(card.label, "Link preview: \(title), news.example")
    }

    func testTheThumbnailShowsOnlyOnceStored() throws {
        let pending = try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor(thumbnail: .pending)))
        XCTAssertNil(pending.thumbnailPosition)
        let failed = try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor(thumbnail: .failed)))
        XCTAssertNil(failed.thumbnailPosition)
        XCTAssertEqual(
            try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor(thumbnail: .stored))).thumbnailPosition,
            0
        )
    }

    func testAnUnopenableURLDrawsNoCard() {
        XCTAssertNil(ConversationPresenter.linkPreviewCard(descriptor(url: "javascript:alert(1)")))
        XCTAssertNil(ConversationPresenter.linkPreviewCard(descriptor(url: "not a url")))
    }

    func testAnUntitledCardIsLabelledByItsHostname() throws {
        let card = try XCTUnwrap(ConversationPresenter.linkPreviewCard(descriptor(title: nil)))
        XCTAssertEqual(card.label, "Link preview: news.example")
    }

    func testAStalePersistedCardIsNotDrawnAfterAnEdit() {
        let message = ConversationMessage(
            id: "edited",
            direction: .incoming,
            kind: .text,
            systemType: nil,
            timestamp: 1000,
            body: "Link removed",
            status: nil,
            quote: nil,
            linkPreview: descriptor()
        )
        let row = ConversationPresenter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
            .row(
                for: message,
                peerName: "Peer"
            )
        XCTAssertNil(row.linkPreview)
    }

    func testTheCardReusesTheQuoteBlockTokensAndKeepsHitTargets() {
        XCTAssertEqual(ConversationStyle.linkPreviewIncomingFill, MsgrColor.surface)
        XCTAssertEqual(ConversationStyle.linkPreviewOutgoingFill, MsgrColor.quoteOnAccent)
        XCTAssertEqual(ConversationStyle.linkPreviewCornerRadius, MsgrMetric.quoteCornerRadius)
        XCTAssertEqual(ConversationStyle.linkPreviewMinHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(ConversationStyle.linkPreviewMinHeight, 44)
        XCTAssertEqual(ConversationStyle.linkPreviewPalette(outgoing: true).text, ConversationStyle.outgoingText)
        XCTAssertEqual(ConversationStyle.linkPreviewPalette(outgoing: false).host, MsgrColor.muted)
    }
}
