import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-9.4-IOS: the archive's read adapters over a real encrypted database. Eligibility comes from the insert-derived
/// `exclude_from_backup` (never a hand-set column): timer 0 is Off and archived, an active timer under one day is
/// excluded (chat or message), exactly one day is archived; system rows and view-once messages are excluded; a quote
/// of an excluded message reads with empty text; only files holding their full pointer material are pointers; and
/// reactions and pins name archived targets by (timestamp, author).
final class MessageStoreBackupTests: XCTestCase {
    private static let local = "11111111-1111-4111-8111-111111111111"
    private static let peer = "22222222-2222-4222-8222-222222222222"
    private static let other = "33333333-3333-4333-8333-333333333333"

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let root = try Fixture.tempDirectory()
        directory = root
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func stores() throws -> (ConversationStore, MessageStore) {
        let database = try XCTUnwrap(database)
        return (ConversationStore(database: database), MessageStore(database: database))
    }

    private func incoming(_ id: String, _ conversation: String, _ timestamp: Int64, timer: Int? = nil) -> NewMessage {
        NewMessage(
            id: id,
            conversationID: conversation,
            timestamp: timestamp,
            body: "body \(id)",
            senderAci: Self.peer,
            direction: .incoming,
            expireTimerSeconds: timer
        )
    }

    func testTimerZeroIsOffAndArchivedWhileAnActiveTimerUnderADayIsExcluded() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        try conversations.insertMessage(incoming("off", "c1", 1000, timer: 0))
        try conversations.insertMessage(incoming("short", "c1", 2000, timer: 3599))
        try conversations.insertMessage(incoming("day", "c1", 3000, timer: 86400))
        try conversations.insertConversation(NewConversation(
            id: "c2", kind: .direct, title: "Short", recipientAci: Self.other, timerSeconds: 3599
        ))
        try conversations.insertMessage(incoming("in-short-chat", "c2", 4000))

        // The signal: the column the insert derived, not a value this test set.
        let excluded = try XCTUnwrap(database).queue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM messages WHERE exclude_from_backup = 1 ORDER BY id")
        }
        XCTAssertEqual(excluded, ["in-short-chat", "short"])

        let archived = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: nil, limit: 50)
        XCTAssertEqual(archived.map(\.messageID), ["off", "day"])
        XCTAssertNil(archived[0].expireTimerSeconds, "timer 0 is Off and is not carried")
        XCTAssertEqual(archived[1].expireTimerSeconds, 86400)
        XCTAssertEqual(
            try messages.backupMessages(conversationID: "c2", localAci: Self.local, after: nil, limit: 50),
            []
        )
    }

    func testSystemRowsAndViewOnceMessagesAreNeverArchived() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        try conversations.insertMessage(incoming("kept", "c1", 1000))
        try conversations.insertMessage(NewMessage(
            id: "system", conversationID: "c1", timestamp: 1500, body: nil, kind: .system, systemType: .unsupported
        ))
        try messages.insertOutgoingAttachment(
            conversationID: "c1",
            body: nil,
            attachments: [Self.attachment(viewOnce: true, withKey: true)],
            timestamp: 2000
        )

        let archived = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: nil, limit: 50)
        XCTAssertEqual(archived.map(\.timestamp), [1000])
    }

    func testAQuoteOfAnExcludedMessageCarriesNoTextAndAQuoteOfAnArchivedOneKeepsIt() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        try conversations.insertMessage(incoming("secret", "c1", 1000, timer: 60))
        try conversations.insertMessage(incoming("open", "c1", 2000))
        var replyToSecret = incoming("reply-secret", "c1", 3000)
        replyToSecret.quoteTimestamp = 1000
        replyToSecret.quoteAuthorAci = Self.peer
        replyToSecret.quoteText = "the excluded words"
        try conversations.insertMessage(replyToSecret)
        let replyToOpen = try messages.insertOutgoing(
            conversationID: "c1",
            body: "sure",
            quote: QuoteReference(timestamp: 2000, authorAci: Self.peer, text: "body open"),
            timestamp: 4000
        )

        let archived = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: nil, limit: 50)
        XCTAssertEqual(archived.map(\.messageID), ["open", "reply-secret", replyToOpen])
        XCTAssertEqual(archived[1].quote, BackupQuoteRow(timestamp: 1000, authorAci: Self.peer, text: ""))
        XCTAssertEqual(archived[2].quote, BackupQuoteRow(timestamp: 2000, authorAci: Self.peer, text: "body open"))
        XCTAssertEqual(archived[2].senderAci, Self.local, "an outgoing message is the local account's")
        XCTAssertEqual(archived[2].status, "sending")
        XCTAssertEqual(archived[0].status, "delivered")
    }

    func testOnlyFilesWithTheirFullPointerMaterialArePointers() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        let withPointer = try messages.insertOutgoingAttachment(
            conversationID: "c1", body: "photo", attachments: [Self.attachment(viewOnce: false, withKey: true)],
            timestamp: 1000
        )
        let withoutKey = try messages.insertOutgoingAttachment(
            conversationID: "c1", body: "stored", attachments: [Self.attachment(viewOnce: false, withKey: false)],
            timestamp: 2000
        )

        let archived = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: nil, limit: 50)
        XCTAssertEqual(archived.map(\.messageID), [withPointer, withoutKey])
        let pointer = try XCTUnwrap(archived[0].attachments.first)
        XCTAssertEqual(pointer.attachmentId, "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c")
        XCTAssertEqual(pointer.key, Data(repeating: 0x11, count: 32))
        XCTAssertEqual(pointer.nonce, Data(repeating: 0x22, count: 12))
        XCTAssertEqual(pointer.width, 1600)
        XCTAssertEqual(archived[1].attachments, [], "a file without its transport key cannot be restored")
    }

    func testReactionsAndPinsNameArchivedTargetsOnly() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        try conversations.insertMessage(incoming("kept", "c1", 1000))
        try conversations.insertMessage(incoming("gone", "c1", 2000, timer: 30))
        let mine = try messages.insertOutgoing(conversationID: "c1", body: "mine", quote: nil, timestamp: 3000)
        for id in ["kept", "gone", mine] {
            try messages.recordOwnReaction(messageID: id, emoji: "👍", remove: false, localAci: Self.local, at: 5000)
            try messages.recordOwnPin(messageID: id, unpin: false, at: 6000)
        }

        let page = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: nil, limit: 50)
        let reactions = try messages.backupReactions(messageIDs: page.map(\.messageID), localAci: Self.local)
        XCTAssertEqual(reactions.map(\.targetTimestamp), [1000, 3000])
        XCTAssertEqual(reactions.map(\.targetAuthorAci), [Self.peer, Self.local])
        XCTAssertEqual(reactions.map(\.authorAci), [Self.local, Self.local])
        let pins = try messages.backupPins(conversationID: "c1", localAci: Self.local)
        XCTAssertEqual(pins.map(\.targetTimestamp), [1000, 3000])
    }

    func testMessagesAreReadAPageAtATimeInOrder() throws {
        let (conversations, messages) = try stores()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: "Mara", recipientAci: Self.peer, timerSeconds: 0
        ))
        for index in 0 ..< 5 {
            try conversations.insertMessage(incoming("m\(index)", "c1", Int64(1000 + index / 2)))
        }
        var cursor: BackupMessageCursor?
        var seen: [String] = []
        var pages = 0
        repeat {
            let page = try messages.backupMessages(conversationID: "c1", localAci: Self.local, after: cursor, limit: 2)
            seen += page.map(\.messageID)
            pages += 1
            cursor = page.count < 2 ? nil : page.last?.cursor
        } while cursor != nil
        XCTAssertEqual(seen, ["m0", "m1", "m2", "m3", "m4"])
        XCTAssertEqual(pages, 3)
    }

    func testConversationsUseTheArchiveKindsAndCarryNoPreferenceOrKey() throws {
        let (conversations, messages) = try stores()
        try conversations.ensureNoteToSelf()
        try conversations.insertConversation(NewConversation(
            id: "c1", kind: .direct, title: nil, recipientAci: Self.peer, pinned: true, timerSeconds: 604_800
        ))
        let rows = try messages.backupConversations()
        let direct = try XCTUnwrap(rows.first { $0.id == "c1" })
        XCTAssertEqual(direct.kind, "direct")
        XCTAssertEqual(direct.peerAci, Self.peer)
        XCTAssertEqual(direct.title, "")
        XCTAssertTrue(direct.pinned)
        XCTAssertEqual(direct.timerSeconds, 604_800)
        let note = try XCTUnwrap(rows.first { $0.id == ConversationStore.noteToSelfID })
        XCTAssertEqual(note.kind, "self")
        XCTAssertNil(note.peerAci)
    }

    private static func attachment(viewOnce: Bool, withKey: Bool) -> NewAttachment {
        NewAttachment(
            remoteID: "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c",
            contentType: "image/jpeg",
            size: 48213,
            width: 1600,
            height: 1200,
            viewOnce: viewOnce,
            digest: Data(repeating: 0x33, count: 32),
            transportKey: withKey ? Data(repeating: 0x11, count: 32) : nil,
            transportNonce: withKey ? Data(repeating: 0x22, count: 12) : nil,
            state: withKey ? .pending : .stored
        )
    }
}
