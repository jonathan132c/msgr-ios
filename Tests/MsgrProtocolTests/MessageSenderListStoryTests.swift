import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-23.16-IOS over real parties (LibSignalClient sessions, encrypted stores, stub relays): Rose posts a text story
/// to a custom list through `sendListStory`, which reuses `postStory` — one `PUT /messages/{aci}` per listed member
/// still accepted and unblocked, every item envelope type `story`, the same document bytes for everyone, a 409 handled
/// by `submit`'s one retry. A member since blocked, now pending, or not on the list gets nothing.
final class MessageSenderListStoryTests: XCTestCase {
    private var directory: URL?
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))
    private static let text = ContentDocument.StoryText(body: "Close friends only", background: "#3E6B14", font: "body")

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose with accepted peers Mara, Jonas and Dad, a blocked and a pending aci, and a list naming Mara, Jonas, the
    /// blocked and the pending aci (never Dad).
    private struct Scene {
        let rose: MessagingParty
        let mara: MessagingParty
        let jonas: MessagingParty
        let dad: MessagingParty
        let blocked: String
        let pending: String
        let listID: String
        let lists: StoryListStore
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        var peers: [MessagingParty] = []
        for name in ["mara", "jonas", "dad"] {
            let peer = try MessagingFixture.party(name, in: root, clock: clock.clock)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            _ = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
            peers.append(peer)
        }
        let blocked = UUID().uuidString.lowercased()
        let blockedID = try rose.conversations.openOrCreateDirectConversation(aci: blocked)
        try rose.conversations.setBlocked(true, conversationID: blockedID)
        let pending = UUID().uuidString.lowercased()
        try rose.conversations.insertConversation(NewConversation(
            id: "pending", kind: .direct, title: "A Stranger", recipientAci: pending, isMessageRequest: true
        ))
        let lists = StoryListStore(database: rose.database)
        let list = try lists.createList(
            name: "Close friends", acis: [peers[0].aci, peers[1].aci, blocked, pending]
        )
        return Scene(
            rose: rose, mara: peers[0], jonas: peers[1], dad: peers[2], blocked: blocked, pending: pending,
            listID: list.id, lists: lists
        )
    }

    private func puts(_ party: MessagingParty) -> [String] {
        party.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT ") }
    }

    func testAListPostReachesOnlyItsStillReachableMembersAsStoryEnvelopes() async throws {
        let scene = try await scene()
        let rose = scene.rose

        let timestamp = try await rose.sender.sendListStory(text: Self.text, listID: scene.listID, lists: scene.lists)

        XCTAssertEqual(
            Set(puts(rose)), [rose.putMessages(to: scene.mara.aci), rose.putMessages(to: scene.jonas.aci)],
            "one PUT per listed, still-accepted member"
        )
        XCTAssertEqual(puts(rose).count, 2)
        for peer in [scene.mara, scene.jonas] {
            let batches = try rose.batches(to: peer.aci)
            XCTAssertEqual(batches.map(\.timestamp), [timestamp])
            XCTAssertEqual(batches.first?.messages.map(\.type), ["story"], "envelope type story on every item")
        }
        XCTAssertTrue(try rose.batches(to: scene.blocked).isEmpty, "the blocked member got the story")
        XCTAssertTrue(try rose.batches(to: scene.pending).isEmpty, "the pending member got the story")
        XCTAssertTrue(try rose.batches(to: scene.dad.aci).isEmpty, "someone off the list got the story")
    }

    /// Every recipient decrypts the same canonical story document (encoded once by `postStory`).
    func testEveryRecipientGetsTheSameStoryDocument() async throws {
        let scene = try await scene()
        let timestamp = try await scene.rose.sender.sendListStory(
            text: Self.text, listID: scene.listID, lists: scene.lists
        )

        let expected = #"{"v":1,"kind":"story","timestamp":\#(timestamp),"text":{"body":"Close friends only","#
            + ##""background":"#3E6B14","font":"body"}}"##
        for peer in [scene.mara, scene.jonas] {
            XCTAssertEqual(try plaintext(from: scene.rose, to: peer), expected)
        }
    }

    /// A 409 for one member is `submit`'s one retry, exactly as for messages: the batch is re-sent once.
    func testA409IsRetriedOnceThroughTheSharedSendPath() async throws {
        let scene = try await scene()
        let rose = scene.rose
        rose.server.replace(
            rose.putMessages(to: scene.mara.aci),
            .json(409, #"{"missingDevices":[],"extraDevices":[]}"#),
            .json(200, "{}")
        )

        try await rose.sender.sendListStory(text: Self.text, listID: scene.listID, lists: scene.lists)

        XCTAssertEqual(try rose.batches(to: scene.mara.aci).count, 2, "the refused batch and exactly one retry")
        XCTAssertEqual(try rose.batches(to: scene.jonas.aci).count, 1)
    }

    func testAnUnknownListOrAnInvalidStorySendsNothing() async throws {
        let scene = try await scene()
        do {
            try await scene.rose.sender.sendListStory(text: Self.text, listID: UUID().uuidString, lists: scene.lists)
            XCTFail("an unknown list was posted")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
        do {
            try await scene.rose.sender.sendListStory(
                text: Self.text, link: "http://example.com", listID: scene.listID, lists: scene.lists
            )
            XCTFail("an invalid story was posted")
        } catch {
            XCTAssertEqual(error, .invalidStory)
        }
        XCTAssertEqual(puts(scene.rose), [])
    }

    /// `recipient`'s plaintext of Rose's last batch to it.
    private func plaintext(from rose: MessagingParty, to recipient: MessagingParty) throws -> String {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: recipient)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: recipient.aci, deviceId: UInt32(recipient.deviceId)),
            sessionStore: recipient.party.store,
            identityStore: recipient.party.store,
            preKeyStore: recipient.party.store,
            signedPreKeyStore: recipient.party.store,
            kyberPreKeyStore: recipient.party.store,
            context: NullContext()
        )
        return try XCTUnwrap(String(bytes: ContentPadding.unpad(padded), encoding: .utf8))
    }
}
