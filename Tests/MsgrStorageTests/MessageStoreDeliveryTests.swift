import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.7-IOS: what live delivery adds to the stores — Undecryptable system rows, `markProcessed` for poison
/// envelopes, the local notification's title, and Reset secure session's `archiveSessions(forName:)`.
final class MessageStoreDeliveryTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func requireStore() throws -> MessageStore {
        try XCTUnwrap(store)
    }

    private func peerConversation() throws -> String {
        try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer.uppercased())
    }

    @discardableResult
    private func apply(_ content: IncomingContent, guid: String = UUID().uuidString) throws -> IncomingApplyOutcome {
        try requireStore().apply(content, guid: guid, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 1000)
    }

    /// MSGR-4.7-IOS AC5: an envelope that failed to decrypt is an Undecryptable system row with its guid recorded, no
    /// body and no unread bump.
    func testAnUndecryptableEnvelopeIsKeptAsASystemRowWithItsGuid() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        guard case let .storedUndecryptable(id) = try apply(.undecryptable(timestamp: 88), guid: "g-poison") else {
            return XCTFail("not stored")
        }

        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.id, id)
        XCTAssertEqual(message.kind, .system)
        XCTAssertEqual(message.systemType, .undecryptable)
        XCTAssertEqual(message.timestamp, 88)
        XCTAssertNil(message.body)
        XCTAssertTrue(try store.isProcessed(guid: "g-poison"))
        XCTAssertEqual(try apply(.undecryptable(timestamp: 88), guid: "g-poison"), .duplicate)
        XCTAssertEqual(
            try XCTUnwrap(database).queue.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT unread_count FROM conversations WHERE id = ?",
                    arguments: [conversation]
                )
            },
            0,
            "an undecryptable row is never unread"
        )
    }

    /// MSGR-4.7-IOS: a poison envelope's guid is recorded without any row, once.
    func testMarkProcessedRecordsOnlyTheGuidOnce() throws {
        let store = try requireStore()

        XCTAssertTrue(try store.markProcessed(guid: "g-call", receivedAt: 5))
        XCTAssertFalse(try store.markProcessed(guid: "g-call", receivedAt: 6), "a second mark is a duplicate")

        XCTAssertTrue(try store.isProcessed(guid: "g-call"))
        XCTAssertEqual(try Fixture.count(XCTUnwrap(database), "SELECT count(*) FROM messages", []), 0)
        XCTAssertEqual(
            try Fixture.count(
                XCTUnwrap(database),
                "SELECT count(*) FROM processed_envelopes WHERE processed_at = 5",
                []
            ),
            1
        )
    }

    /// MSGR-4.7-IOS: the local notification's title is the conversation title, nil when untitled; never an aci.
    func testNotificationTitleIsTheConversationTitleOnly() throws {
        let store = try requireStore()
        guard case let .storedText(id, conversation) = try apply(.text(timestamp: 1, body: "secret", quote: nil)) else {
            return XCTFail("not stored")
        }
        XCTAssertNil(try store.notificationTitle(messageID: id), "untitled reads nil, never the aci")

        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Mara' WHERE id = ?", arguments: [conversation])
        }

        XCTAssertEqual(try store.notificationTitle(messageID: id), "Mara")
        XCTAssertNil(try store.notificationTitle(messageID: "missing"))
    }

    /// MSGR-4.10-IOS: the notification preview is an incoming text's trimmed body; anything without displayable text
    /// (blank, a system row, an attachment, an outgoing row, a gone message) is nil, so the banner says "New message".
    func testNotificationPreviewIsOnlyAnIncomingTextsDisplayableBody() throws {
        let store = try requireStore()
        let stored = try apply(.text(timestamp: 1, body: "  See you at 6\n", quote: nil))
        guard case let .storedText(text, conversation) = stored else { return XCTFail("not stored") }
        guard case let .storedText(blank, _) = try apply(.text(timestamp: 2, body: " \n\t ", quote: nil)) else {
            return XCTFail("not stored")
        }
        guard case let .storedUndecryptable(system) = try apply(.undecryptable(timestamp: 3)) else {
            return XCTFail("not stored")
        }
        let outgoing = try store.insertOutgoing(conversationID: conversation, body: "mine", quote: nil, timestamp: 4)
        // An attachment message is a `text` row (its body the caption) with `attachments` children.
        guard case let .storedText(captioned, _) = try apply(.text(timestamp: 5, body: "caption", quote: nil)) else {
            return XCTFail("not stored")
        }
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, state)
                VALUES (?, 0, 'image/jpeg', 10, 1, x'00', 'pending')
                """,
                arguments: [captioned]
            )
        }

        XCTAssertEqual(try store.notificationPreview(messageID: text), "See you at 6")
        XCTAssertNil(try store.notificationPreview(messageID: blank), "a blank body is no preview")
        XCTAssertNil(try store.notificationPreview(messageID: system), "a system row has no displayable text")
        XCTAssertNil(try store.notificationPreview(messageID: captioned), "an attachment's caption was previewed")
        XCTAssertNil(try store.notificationPreview(messageID: outgoing))
        XCTAssertNil(try store.notificationPreview(messageID: "missing"))
    }

    /// MSGR-4.7-IOS Reset secure session: every device session of an aci is archived, other acis are untouched.
    func testArchiveSessionsArchivesEveryDeviceOfTheName() throws {
        let root = try XCTUnwrap(directory)
        let alice = try Fixture.party(name: "alice", in: root)
        let bob = try Fixture.party(name: "bob", in: root)
        let carol = try Fixture.party(name: "carol", in: root)
        for (peer, deviceId) in [(bob, UInt32(1)), (bob, 2), (carol, 1)] {
            try startSession(from: alice, to: peer, deviceId: deviceId)
        }
        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "bob"), [1, 2])

        try alice.store.archiveSessions(forName: "bob")

        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "bob"), [], "no bob session stays active")
        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "carol"), [1], "another peer is untouched")
        try alice.store.archiveSessions(forName: "nobody")
    }

    /// A session from `from` to `to`'s device `deviceId`, from a fresh bundle signed by `to`'s identity.
    private func startSession(from: Party, to: Party, deviceId: UInt32) throws {
        let signed = PrivateKey.generate()
        let kyber = KEMKeyPair.generate()
        let bundle = try PreKeyBundle(
            registrationId: to.registrationId,
            deviceId: deviceId,
            prekeyId: 1,
            prekey: PrivateKey.generate().publicKey,
            signedPrekeyId: 1,
            signedPrekey: signed.publicKey,
            signedPrekeySignature: to.identity.privateKey.generateSignature(message: signed.publicKey.serialize()),
            identity: to.identity.identityKey,
            kyberPrekeyId: 1,
            kyberPrekey: kyber.publicKey,
            kyberPrekeySignature: to.identity.privateKey.generateSignature(message: kyber.publicKey.serialize())
        )
        try processPreKeyBundle(
            bundle,
            for: ProtocolAddress(name: to.address.name, deviceId: deviceId),
            ourAddress: from.address,
            sessionStore: from.store,
            identityStore: from.store,
            context: NullContext()
        )
    }
}
