import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrStorage
import XCTest

/// The same messaging adapter used by the composer UI must receive the real encrypted send.
final class LinkPreviewUIRelayTests: XCTestCase {
    func testEscapedHTMLTitleRemainsPlainTextAcrossTheEncryptedRoundTrip() async throws {
        let fixture = try ShellFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let conversations = ConversationStore(database: fixture.database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: ConversationFixture.peerAci)
        let url = try XCTUnwrap(URL(string: "https://news.example/plain-title"))
        let title = LinkPreviewRules.sanitizedTitle("&lt;vector&gt; guide &amp;amp;")
        let description = LinkPreviewRules.sanitizedDescription("Use &lt;item&gt; &amp; keep &amp;lt; literal")
        XCTAssertEqual(title, "<vector> guide &amp;")
        XCTAssertEqual(description, "Use <item> & keep &lt; literal")
        let draft = LinkPreviewDraft(url: url, title: title, description: description, image: nil)
        let body = "Read \(url.absoluteString)"
        try await UITestConversationMessaging(database: fixture.launch).sendText(
            conversationID: conversation, body: body, quoteMessageID: nil, linkPreview: draft
        )
        let received = try XCTUnwrap(MessageStore(database: fixture.database)
            .snapshot(conversationID: conversation).messages.last)
        XCTAssertEqual(received.direction, .incoming)
        XCTAssertEqual(received.body, body)
        XCTAssertEqual(received.linkPreview?.title, title, "encrypted send/receive changed the plain title")
        XCTAssertEqual(received.linkPreview?.description, description)
        XCTAssertEqual(draft.title, title, "the composer reinterpreted plain metadata as HTML")
        XCTAssertEqual(draft.description, description)
    }

    func testTheComposerAdapterStoresADecryptedIncomingCard() async throws {
        let fixture = try ShellFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let conversations = ConversationStore(database: fixture.database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: ConversationFixture.peerAci)
        let url = try XCTUnwrap(URL(string: "https://news.example/agreements/okafor?ref=msgr"))
        let body = "Here it is \(url.absoluteString) for tonight"
        let adapter = UITestConversationMessaging(database: fixture.launch)
        try await adapter.sendText(
            conversationID: conversation, body: body, quoteMessageID: nil,
            linkPreview: ConversationFixture.linkPreviewDraft(url: url, image: nil)
        )
        let received = try XCTUnwrap(MessageStore(database: fixture.database)
            .snapshot(conversationID: conversation).messages.last)
        XCTAssertEqual(received.direction, .incoming, "the UI adapter bypassed the encrypted receive path")
        XCTAssertEqual(received.body, body)
        XCTAssertEqual(received.linkPreview?.url, url.absoluteString)
        XCTAssertEqual(received.linkPreview?.title, ConversationFixture.linkPreviewDraftTitle)
    }
}
