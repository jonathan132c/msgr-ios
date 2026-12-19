import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-19.5-IOS: the storage half of reaction notifications over a real encrypted temp database, every row written
/// through the production writes (`insertOutgoing` / `insertOutgoingAttachment`, `apply(.reaction)`): which reactions
/// are owed, what the target is ("comment" / "photo" / "file") and which emoji it carries (MSGR-5.26-IOS: the copy's
/// input), and the once-only mark / lookup / prune.
final class MessageStoreReactionNotificationTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private let peer = UUID().uuidString.lowercased()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> (MessageStore, String) {
        let database = try XCTUnwrap(database)
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: peer)
        try database.queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET title = 'Mara Jennings' WHERE id = ?", arguments: [conversation]
            )
        }
        return (MessageStore(database: database), conversation)
    }

    private func file(_ contentType: String) -> NewAttachment {
        NewAttachment(remoteID: nil, contentType: contentType, size: 1, digest: Data(count: 32), state: .failed)
    }

    private struct NoNotice: Error {}

    /// The peer reacts to the message with content timestamp `target` (authored by `author`, default this account).
    @discardableResult
    private func react(
        _ messages: MessageStore,
        target: Int64,
        author: String = "00000000-0000-4000-8000-000000000001",
        remove: Bool = false,
        at timestamp: Int64,
        receivedAt: Int64 = 10000,
        sender: String? = nil,
        emoji: String = "❤️"
    ) throws -> IncomingApplyOutcome {
        try messages.apply(
            .reaction(
                target: InteractionTarget(timestamp: target, authorAci: author),
                emoji: emoji, remove: remove, timestamp: timestamp
            ),
            guid: UUID().uuidString, sourceAci: sender ?? peer, sourceDeviceId: 1, receivedAt: receivedAt
        )
    }

    private func notice(_ outcome: IncomingApplyOutcome) throws -> ReactionNotice {
        guard case let .reactionApplied(_, notice?) = outcome else {
            XCTFail("no notice in \(outcome)")
            throw NoNotice()
        }
        return notice
    }

    // MARK: - Kinds (AC1 / AC2)

    func testATextReadsAsAComment() throws {
        let (messages, conversation) = try store()
        let id = try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        let owed = try notice(react(messages, target: 100, at: 200))

        let notification = try XCTUnwrap(messages.reactionNotification(for: owed))

        XCTAssertEqual(owed.messageID, id)
        XCTAssertEqual(notification.kind, .comment)
        XCTAssertEqual(notification.title, "Mara Jennings")
        XCTAssertEqual(notification.conversationID, conversation)
        XCTAssertFalse(notification.alreadyNotified)
    }

    /// MSGR-11.277-IOS: the in-app banner's avatar draws the reactor's stored "allows screenshots" flag.
    func testTheReadModelCarriesTheReactorsStoredScreenshotFlag() throws {
        let (messages, conversation) = try store()
        _ = try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        let owed = try notice(react(messages, target: 100, at: 200))
        XCTAssertFalse(try XCTUnwrap(messages.reactionNotification(for: owed)).peerScreenshotsAllowed)

        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        let key = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: peer, key: key)
        let flagged = FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: true)
        XCTAssertTrue(try peers.recordFetch(aci: peer, key: key, profile: flagged, now: 1))
        XCTAssertTrue(try XCTUnwrap(messages.reactionNotification(for: owed)).peerScreenshotsAllowed)
    }

    func testAnImageAttachmentReadsAsAPhotoAndAnyOtherFileAsAFile() throws {
        let (messages, conversation) = try store()
        try messages.insertOutgoingAttachment(
            conversationID: conversation, body: "Look", attachments: [file("image/jpeg")], timestamp: 100
        )
        try messages.insertOutgoingAttachment(
            conversationID: conversation, body: nil, attachments: [file("application/pdf")], timestamp: 101
        )
        // A voice message is a file too: the copy names only comment / photo / file.
        try messages.insertOutgoingAttachment(
            conversationID: conversation, body: nil, attachments: [file("audio/mp4")], timestamp: 102
        )

        let photo = try messages.reactionNotification(for: notice(react(messages, target: 100, at: 200)))
        let pdf = try messages.reactionNotification(for: notice(react(messages, target: 101, at: 201)))
        let voice = try messages.reactionNotification(for: notice(react(messages, target: 102, at: 202)))

        XCTAssertEqual(photo?.kind, .photo)
        XCTAssertEqual(pdf?.kind, .file)
        XCTAssertEqual(voice?.kind, .file)
    }

    func testALinkPreviewThumbnailDoesNotMakeATextAPhoto() throws {
        let (messages, conversation) = try store()
        let id = try messages.insertOutgoingAttachment(
            conversationID: conversation, body: "https://example.com", attachments: [file("image/jpeg")],
            timestamp: 100
        )
        // The stored shape of a link preview's thumbnail (MSGR-5.13-IOS): an image row with role 'linkPreview'.
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE attachments SET role = 'linkPreview' WHERE message_id = ?", arguments: [id])
        }

        let notification = try messages.reactionNotification(for: notice(react(messages, target: 100, at: 200)))

        XCTAssertEqual(notification?.kind, .comment)
    }

    // MARK: - Who is owed (AC5)

    func testAReactionToThePeersOwnMessageOrARemovalIsNotOwed() throws {
        let (messages, conversation) = try store()
        let mine = try messages.insertOutgoing(conversationID: conversation, body: "Mine", quote: nil, timestamp: 100)
        let theirs = UUID().uuidString.lowercased()
        try ConversationStore(database: XCTUnwrap(database)).insertMessage(NewMessage(
            id: theirs, conversationID: conversation, timestamp: 150, body: "Theirs", direction: .incoming
        ))

        let toTheirOwn = try react(messages, target: 150, author: peer, at: 200)
        let removed = try react(messages, target: 100, remove: true, at: 201)

        XCTAssertEqual(toTheirOwn, .reactionApplied(messageID: theirs), "applied, but owed nothing")
        XCTAssertEqual(removed, .reactionApplied(messageID: mine))
        XCTAssertNil(try messages.newestOwedReaction(receivedSince: 0))
    }

    /// The account's own reaction (local or synced: sender = this account) never resolves to a notification.
    func testTheUsersOwnReactionNeverResolves() throws {
        let (messages, conversation) = try store()
        let id = try messages.insertOutgoing(conversationID: conversation, body: "Mine", quote: nil, timestamp: 100)
        let me = "00000000-0000-4000-8000-000000000001"
        try messages.recordOwnReaction(messageID: id, emoji: "👍", remove: false, localAci: me, at: 300)

        let own = ReactionNotice(messageID: id, reactorAci: me, reactedAt: 300)
        XCTAssertNil(try messages.reactionNotification(for: own))
        XCTAssertNil(try messages.newestOwedReaction(receivedSince: 0))
    }

    /// A replaced emoji is a new notice; the old one no longer resolves.
    func testAReplacedReactionNoLongerResolvesAndTheNewOneDoes() throws {
        let (messages, conversation) = try store()
        try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        let first = try notice(react(messages, target: 100, at: 200))
        let second = try notice(react(messages, target: 100, at: 300, receivedAt: 10001, emoji: "👎"))

        XCTAssertNil(try messages.reactionNotification(for: first))
        XCTAssertEqual(try messages.reactionNotification(for: second)?.emoji, "👎", "the NEW emoji, not the first")
        XCTAssertEqual(try messages.newestOwedReaction(receivedSince: 0), second)
    }

    /// MSGR-5.26-IOS: the read model carries the stored emoji, which picks the notification's copy.
    func testTheReadModelCarriesTheStoredEmoji() throws {
        let (messages, conversation) = try store()
        try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        let owed = try notice(react(messages, target: 100, at: 200, emoji: "👎"))

        XCTAssertEqual(try messages.reactionNotification(for: owed)?.emoji, "👎")
    }

    // MARK: - Once only

    func testMarkingAnnouncesOnceAndTheLookupIsBoundedByLocalReceipt() throws {
        let (messages, conversation) = try store()
        try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        let owed = try notice(react(messages, target: 100, at: 200, receivedAt: 5000))

        XCTAssertNil(try messages.newestOwedReaction(receivedSince: 5001), "received before the lookback")
        XCTAssertEqual(try messages.newestOwedReaction(receivedSince: 5000), owed)

        try messages.markReactionNotified(owed)

        XCTAssertNil(try messages.newestOwedReaction(receivedSince: 0))
        XCTAssertEqual(try messages.reactionNotification(for: owed)?.alreadyNotified, true)
    }

    func testPruneDropsAnnouncedAndExpiredRecordsAndKeepsRecentOwedOnes() throws {
        let (messages, conversation) = try store()
        try messages.insertOutgoing(conversationID: conversation, body: "a", quote: nil, timestamp: 100)
        try messages.insertOutgoing(conversationID: conversation, body: "b", quote: nil, timestamp: 101)
        try messages.insertOutgoing(conversationID: conversation, body: "c", quote: nil, timestamp: 102)
        let announced = try notice(react(messages, target: 100, at: 200, receivedAt: 9000))
        _ = try notice(react(messages, target: 101, at: 201, receivedAt: 1000))
        let recent = try notice(react(messages, target: 102, at: 202, receivedAt: 9000))
        try messages.markReactionNotified(announced)

        try messages.pruneReactionNotifications(receivedBefore: 5000)

        let database = try XCTUnwrap(database)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM reaction_notifications", []), 1)
        XCTAssertEqual(try messages.newestOwedReaction(receivedSince: 0), recent)
    }

    func testDeletingTheMessageDeletesItsOwedRecord() throws {
        let (messages, conversation) = try store()
        let id = try messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 100)
        try react(messages, target: 100, at: 200)

        try messages.deleteForMe(messageID: id)

        let database = try XCTUnwrap(database)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM reaction_notifications", []), 0)
    }
}
