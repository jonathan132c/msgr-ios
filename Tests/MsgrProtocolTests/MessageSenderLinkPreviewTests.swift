import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.13-IOS, AC1 / AC2 / AC3 over the real pipeline (two identities, RouteStubURLProtocol): a text with a card is
/// sent as LibSignal ciphertext whose relay body carries no plaintext url / title / description, its thumbnail goes
/// to the object store as sealed bytes only, the receiver stores the same card with the text (thumbnail pending, then
/// downloaded from the stubbed relay object route — never from the linked site), and a card whose url is not in the
/// body is never sent.
final class MessageSenderLinkPreviewTests: XCTestCase {
    private var directory: URL?
    private static let url = "https://news.example/agreements/okafor?ref=msgr"
    private static let body = "Signed copy: \(url) tonight"
    private static let title = "Okafor & Co sign the agreement"
    private static let summary = "Both parties approved the final terms."

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testACardTravelsEncryptedAndTheReceiverStoresItWithoutContactingTheSite() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        let photo = try AttachmentFixture.photo(side: 300)
        let stripped = try ImageMetadataStripper.strip(photo, maxPixel: LinkPreviewRules.maxThumbnailPixel)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            alice,
            id: id,
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.data.count))
        )
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)

        let sentID = try await AttachmentFixture.sender(for: alice, root: root).sendText(
            conversationID: conversation,
            body: Self.body,
            linkPreview: OutgoingLinkPreview(url: Self.url, title: Self.title, description: Self.summary, image: photo)
        )

        // The sender's own row carries the card and a stored, re-sealed thumbnail.
        let own = try XCTUnwrap(alice.messages.linkPreview(messageID: sentID))
        XCTAssertEqual(own.url, Self.url)
        XCTAssertEqual(own.title, Self.title)
        XCTAssertEqual(own.thumbnail?.state, .stored)

        // The relay saw only ciphertext: no plaintext url, title or description in the message submission.
        let submissions = alice.server.requests(alice.putMessages(to: bob.aci)).compactMap(\.httpBody)
        XCTAssertFalse(submissions.isEmpty)
        for submission in submissions {
            for plaintext in [Self.url, Self.title, Self.summary, "news.example"] {
                XCTAssertNil(submission.range(of: Data(plaintext.utf8)), "the relay saw \(plaintext)")
            }
        }
        let put = try XCTUnwrap(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let ciphertext = try XCTUnwrap(put.httpBody)
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(ciphertext.range(of: stripped.data.prefix(64)), "plaintext thumbnail reached the object store")

        try await assertReceiverStoresTheCard(bob: bob, from: alice, root: root, id: id, ciphertext: ciphertext)
    }

    /// The receive half of the test above: Bob stores the card with the text and downloads its thumbnail only from
    /// the stubbed relay object route, never from the linked site.
    private func assertReceiverStoresTheCard(
        bob: MessagingParty,
        from alice: MessagingParty,
        root: URL,
        id: String,
        ciphertext: Data
    ) async throws {
        // Bob decrypts the same card; the thumbnail is pending until his downloader fetches it after the ack.
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedAttachment(bobMessageID, _) = outcome else { return XCTFail("unexpected \(outcome)") }
        let received = try XCTUnwrap(bob.messages.linkPreview(messageID: bobMessageID))
        XCTAssertEqual(received.url, Self.url)
        XCTAssertEqual(received.title, Self.title)
        XCTAssertEqual(received.description, Self.summary)
        XCTAssertEqual(received.thumbnail?.state, .pending)
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let row = try XCTUnwrap(bob.messages.snapshot(conversationID: bobConversation).messages.last)
        XCTAssertEqual(row.body, Self.body, "the original text is intact")
        XCTAssertEqual(row.attachments, [], "the thumbnail never shows as an attachment bubble")
        XCTAssertEqual(row.linkPreview, received)

        AttachmentFixture.scriptDownload(bob, id: id, serving: RouteResponse(status: 200, body: ciphertext))
        let downloader = AttachmentDownloader(
            messages: bob.messages,
            client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: AttachmentFixture.store(for: bob, root: root),
            isProtectedDataAvailable: { true }
        )
        let report = await downloader.downloadPending()
        XCTAssertEqual(report.stored, 1)
        XCTAssertEqual(try bob.messages.linkPreview(messageID: bobMessageID)?.thumbnail?.state, .stored)

        // Receiving made zero requests to the linked site: the process-wide sentinel saw nothing, and the relay saw
        // only the receipt and the download-url / object GET.
        XCTAssertEqual(LinkedSiteSentinel.hits, [], "the receiver contacted the linked site")
        XCTAssertEqual(
            Set(bob.server.requests.map(RouteStubURLProtocol.route(of:))).subtracting([ProtocolFixture.putKeys]),
            [
                "PUT /v1/messages/\(alice.aci)",
                "GET /v1/attachments/\(id)/download-url",
                "GET \(AttachmentFixture.objectPath(id))",
            ]
        )
    }

    override func setUp() {
        super.setUp()
        LinkedSiteSentinel.install()
    }

    override func tearDown() {
        LinkedSiteSentinel.uninstall()
        super.tearDown()
    }

    func testACardWhoseURLIsNotInTheBodyIsNeverSent() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)

        let sentID = try await alice.sender.sendText(
            conversationID: conversation,
            body: "no link here",
            linkPreview: OutgoingLinkPreview(url: Self.url, title: "Bait", description: nil, image: nil)
        )

        XCTAssertNil(try alice.messages.linkPreview(messageID: sentID), "a card absent from the body was stored")
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedText(bobMessageID, _) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertNil(try bob.messages.linkPreview(messageID: bobMessageID))
        XCTAssertEqual(
            alice.server.requests.filter { RouteStubURLProtocol.route(of: $0) == AttachmentFixture.uploadURLRoute },
            [],
            "nothing was uploaded for a dropped card"
        )
    }

    func testThumbnailUploadCannotReverseTwoTextsSentInOrder() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let sender = AttachmentFixture.sender(for: alice, root: root)
        let image = try AttachmentFixture.photo(side: 64)
        let stripped = try ImageMetadataStripper.strip(image, maxPixel: LinkPreviewRules.maxThumbnailPixel)
        AttachmentFixture.scriptUpload(
            alice, id: UUID().uuidString.lowercased(),
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.data.count))
        )
        let arrived = expectation(description: "first text is awaiting its thumbnail upload")
        alice.server.hold(AttachmentFixture.uploadURLRoute) { arrived.fulfill() }
        defer { alice.server.release(AttachmentFixture.uploadURLRoute) }
        let outgoing = OutgoingLinkPreview(url: Self.url, title: Self.title, description: nil, image: image)
        let body = Self.body
        let first = Task.detached { [sender, conversation, outgoing, body] in
            try await sender.sendText(conversationID: conversation, body: body, linkPreview: outgoing)
        }
        await fulfillment(of: [arrived], timeout: 10)
        let secondID = try await sender.sendText(conversationID: conversation, body: "Second text")
        alice.server.release(AttachmentFixture.uploadURLRoute)
        let firstID = try await first.value
        let firstTimestamp: Int64 = try XCTUnwrap(MessagingFixture.column(
            alice.database,
            "timestamp",
            messageID: firstID
        ))
        let secondTimestamp: Int64 = try XCTUnwrap(MessagingFixture.column(
            alice.database,
            "timestamp",
            messageID: secondID
        ))
        XCTAssertLessThan(firstTimestamp, secondTimestamp, "a slow thumbnail must not reverse message history")
    }

    func testAThumbnailThatCannotBeUploadedLeavesATextOnlyCard() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        alice.server.on(AttachmentFixture.uploadURLRoute, .json(429, #"{"retryAfter":60}"#))
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)

        let sentID = try await AttachmentFixture.sender(for: alice, root: root).sendText(
            conversationID: conversation,
            body: Self.body,
            linkPreview: OutgoingLinkPreview(
                url: Self.url,
                title: Self.title,
                description: nil,
                image: AttachmentFixture.photo(side: 64)
            )
        )

        let card = try XCTUnwrap(alice.messages.linkPreview(messageID: sentID))
        XCTAssertNil(card.thumbnail, "a failed thumbnail upload must not cost the card or the text")
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: sentID) as String?, "sent")
    }
}
