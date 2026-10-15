import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Records which messages' attachment files were removed, deleting a real temp file per file id so a test can watch
/// the file itself disappear.
final class RecordingAttachmentFiles: AttachmentFileRemoving, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: URL] = [:]
    private var removedFiles: [(messageID: String, fileIDs: [String])] = []

    /// `fileID` (an `attachments.local_file`) lives at `file`.
    func store(_ file: URL, as fileID: String) {
        lock.withLock { files[fileID] = file }
    }

    var removed: [String] {
        lock.withLock { removedFiles.map(\.messageID) }
    }

    var removedFileIDs: [[String]] {
        lock.withLock { removedFiles.map(\.fileIDs) }
    }

    func removeAttachmentFiles(messageID: String, fileIDs: [String]) {
        let urls = lock.withLock { () -> [URL] in
            removedFiles.append((messageID, fileIDs))
            return fileIDs.compactMap { files.removeValue(forKey: $0) }
        }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// MSGR-5.3-IOS: disappearing messages in storage — the two countdown rules, the timer-change system rows, the backup
/// flag, the default timer for new chats and the deletion of expired messages (row, attachment file, quotes, chat-list
/// preview). Every instant is injected (ms-epoch), never read from a clock.
final class MessageStoreTimerTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    /// T: 2027-01-15 08:00:00 UTC in ms.
    private static let start: Int64 = 1_800_000_000_000

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?
    private let attachments = RecordingAttachmentFiles()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database, attachmentFiles: attachments)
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

    private func peerConversation(timer: Int? = nil) throws -> String {
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        if let timer {
            try XCTUnwrap(database).queue.write { db in
                try db.execute(
                    sql: "UPDATE conversations SET timer_seconds = ?, title = 'Maya' WHERE id = ?",
                    arguments: [timer, conversation]
                )
            }
        }
        return conversation
    }

    private func column<T: DatabaseValueConvertible>(_ name: String, of id: String) throws -> T? {
        try XCTUnwrap(database).queue.read { db in
            try T.fetchOne(db, sql: "SELECT \(name) FROM messages WHERE id = ?", arguments: [id])
        }
    }

    private func exists(_ id: String) throws -> Bool {
        try Fixture.count(XCTUnwrap(database), "SELECT count(*) FROM messages WHERE id = ?", [id]) == 1
    }

    @discardableResult
    private func apply(_ content: IncomingContent, at receivedAt: Int64 = start) throws -> IncomingApplyOutcome {
        try requireStore().apply(
            content,
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: receivedAt
        )
    }

    private func incomingText(_ body: String, at timestamp: Int64, timer: Int?) throws -> String {
        guard case let .storedText(id, _) = try apply(
            .text(timestamp: timestamp, body: body, quote: nil, expireTimerSeconds: timer)
        ) else {
            XCTFail("not stored")
            return ""
        }
        return id
    }

    // MARK: - Countdown rules (AC2)

    func testAnOutgoingMessageExpiresTimerAfterItWasSent() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 30)

        let id = try store.insertOutgoing(conversationID: conversation, body: "hi", quote: nil, timestamp: Self.start)

        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 30000, "T + 30 s")
        XCTAssertEqual(try column("expire_timer_seconds", of: id) as Int?, 30)
    }

    func testAnOutgoingMessageWithoutATimerNeverExpires() throws {
        let store = try requireStore()
        let conversation = try peerConversation()

        let id = try store.insertOutgoing(conversationID: conversation, body: "hi", quote: nil, timestamp: Self.start)

        XCTAssertNil(try column("expires_at", of: id) as Int64?)
        XCTAssertNil(try column("expire_timer_seconds", of: id) as Int?)
    }

    func testAnIncomingMessageHasNoExpiryUntilReadThenExpiresTimerAfterTheRead() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        let id = try incomingText("vanishing", at: Self.start, timer: 30)

        XCTAssertNil(try column("expires_at", of: id) as Int64?, "NULL before the read")
        XCTAssertEqual(try column("expire_timer_seconds", of: id) as Int?, 30, "the sender's timer is kept")

        try store.markRead(conversationID: conversation, messageIDs: [id], readAt: Self.start + 100_000)

        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 130_000, "read at T + 100 s, +30 s")
        try store.markRead(conversationID: conversation, messageIDs: [id], readAt: Self.start + 500_000)
        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 130_000, "a second read never resets")
    }

    func testTheSendersTimerWinsOverALaggingLocalSetting() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 604_800)
        let id = try incomingText("short", at: Self.start, timer: 30)

        try store.markRead(conversationID: conversation, messageIDs: [id], readAt: Self.start)

        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 30000)
    }

    // MARK: - Backup flag (AC4)

    func testEveryMessageInAFiveMinuteChatIsExcludedFromBackup() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 300)

        let outgoing = try store.insertOutgoing(conversationID: conversation, body: "o", quote: nil, timestamp: 1)
        let incoming = try incomingText("i", at: 2, timer: 300)
        let system = try store.setLocalTimer(conversationID: conversation, seconds: 300, timestamp: 3)

        for id in [outgoing, incoming, system] {
            XCTAssertEqual(try column("exclude_from_backup", of: id) as Int?, 1, id)
        }
    }

    func testMessagesInAOneDayChatAreBackedUp() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 86400)

        let outgoing = try store.insertOutgoing(conversationID: conversation, body: "o", quote: nil, timestamp: 1)
        let incoming = try incomingText("i", at: 2, timer: 86400)

        XCTAssertEqual(try column("exclude_from_backup", of: outgoing) as Int?, 0)
        XCTAssertEqual(try column("exclude_from_backup", of: incoming) as Int?, 0)
    }

    func testTheChatListWriterSharesTheBackupRule() throws {
        let conversation = try peerConversation(timer: 30)
        try XCTUnwrap(conversations).insertMessage(
            NewMessage(id: "fixture", conversationID: conversation, timestamp: 1, body: "x")
        )
        XCTAssertEqual(try column("exclude_from_backup", of: "fixture") as Int?, 1)
    }

    // MARK: - Timer changes (AC1's storage half)

    func testALocalTimerChangeStoresTheTimerAndTheExactSystemRow() throws {
        let store = try requireStore()
        let conversation = try peerConversation()

        let id = try store.setLocalTimer(conversationID: conversation, seconds: 604_800, timestamp: 9)

        XCTAssertEqual(try store.timerSeconds(conversationID: conversation), 604_800)
        let snapshot = try store.snapshot(conversationID: conversation)
        XCTAssertEqual(snapshot.timerSeconds, 604_800)
        let row = try XCTUnwrap(snapshot.messages.first { $0.id == id })
        XCTAssertEqual(row.kind, .system)
        XCTAssertNil(row.systemType)
        XCTAssertEqual(row.body, "You set disappearing messages to 1 week")

        let off = try store.setLocalTimer(conversationID: conversation, seconds: 0, timestamp: 10)
        XCTAssertNil(try store.timerSeconds(conversationID: conversation))
        XCTAssertEqual(try column("body", of: off) as String?, "You turned off disappearing messages")
    }

    func testAnIncomingTimerUpdateNamesThePeerByTitleOrUnknown() throws {
        let store = try requireStore()
        let untitled = try peerConversation()
        guard case let .timerApplied(first, conversation) = try apply(
            .timerUpdate(timestamp: 5, expireTimerSeconds: 30)
        ) else { return XCTFail("not applied") }
        XCTAssertEqual(conversation, untitled)
        XCTAssertEqual(try column("body", of: first) as String?, "Unknown set disappearing messages to 30 seconds")
        XCTAssertEqual(try store.timerSeconds(conversationID: conversation), 30)

        _ = try peerConversation(timer: 30)
        guard case let .timerApplied(second, _) = try apply(.timerUpdate(timestamp: 6, expireTimerSeconds: 0)) else {
            return XCTFail("not applied")
        }
        XCTAssertEqual(try column("body", of: second) as String?, "Maya turned off disappearing messages")
        XCTAssertNil(try store.timerSeconds(conversationID: conversation))
    }

    // MARK: - Default timer for new chats

    func testANewConversationStartsWithTheDefaultTimer() throws {
        let database = try XCTUnwrap(database)
        var preferences = PrivacyPreferences.defaults
        preferences.defaultTimerSeconds = 3600
        try PreferencesStore(database: database).write(preferences)

        let opened = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        XCTAssertEqual(try requireStore().timerSeconds(conversationID: opened), 3600)

        let other = "0b7d3c1a-2f4e-4a6b-8c9d-1e2f3a4b5c6d"
        guard case let .storedText(_, received) = try requireStore().apply(
            .text(timestamp: 1, body: "first contact", quote: nil),
            guid: "g-new",
            sourceAci: other,
            sourceDeviceId: 1,
            receivedAt: 1
        ) else { return XCTFail("not stored") }
        XCTAssertEqual(try requireStore().timerSeconds(conversationID: received), 3600, "the receive path too")

        try XCTUnwrap(conversations).insertConversation(NewConversation(id: "inserted", kind: .group, title: "G"))
        XCTAssertEqual(try requireStore().timerSeconds(conversationID: "inserted"), 3600)
        try XCTUnwrap(conversations).insertConversation(
            NewConversation(id: "explicit", kind: .group, title: "H", timerSeconds: 0)
        )
        XCTAssertNil(try requireStore().timerSeconds(conversationID: "explicit"), "an explicit Off wins")
    }

    func testWithTheDefaultOffANewConversationHasNoTimer() throws {
        let opened = try peerConversation()
        XCTAssertNil(try requireStore().timerSeconds(conversationID: opened))
    }

    // MARK: - Expiry (AC3)

    func testAnExpiredMessageItsAttachmentFileAndItsQuotesAreGoneAndThePreviewFallsBack() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 1)
        let previous = try incomingText("previous survives", at: Self.start - 10000, timer: nil)
        let expiring = try store.insertOutgoing(
            conversationID: conversation,
            body: "secret",
            quote: nil,
            timestamp: Self.start
        )
        XCTAssertEqual(try column("expires_at", of: expiring) as Int64?, Self.start + 1000, "1 s ahead")
        let reply = try store.insertOutgoing(
            conversationID: conversation,
            body: "about that",
            quote: QuoteReference(timestamp: Self.start, authorAci: nil, text: "secret"),
            timestamp: Self.start + 2000
        )
        try XCTUnwrap(database).queue.write { db in
            // The reply quotes M but itself lives on (no timer) so its quote scrub is observable.
            try db.execute(sql: "UPDATE messages SET expires_at = NULL WHERE id = ?", arguments: [reply])
        }
        let file = try XCTUnwrap(directory).appendingPathComponent("attachment.bin")
        try Data("photo".utf8).write(to: file)
        let fileID = "7c2e3f40-5162-4374-a859-6a7b8c9daebf"
        try storedAttachment(fileID, of: expiring)
        attachments.store(file, as: fileID)

        XCTAssertTrue(try store.deleteExpired(now: MessageStore.date(Self.start)).isEmpty, "nothing due yet")
        XCTAssertEqual(try store.nextExpiry(), MessageStore.date(Self.start + 1000))

        let deleted = try store.deleteExpired(now: MessageStore.date(Self.start + 1000))

        XCTAssertEqual(deleted, [expiring])
        XCTAssertFalse(try exists(expiring), "the row is gone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "its attachment file is gone")
        XCTAssertEqual(attachments.removed, [expiring])
        XCTAssertEqual(attachments.removedFileIDs, [[fileID]], "the file id was read before the cascade took its row")
        XCTAssertNil(try column("quote_text", of: reply) as String?, "the quote of it is gone")
        XCTAssertNil(try column("quote_timestamp", of: reply) as Int64?)
        XCTAssertEqual(try column("body", of: reply) as String?, "about that", "the replying message survives")
        XCTAssertTrue(try exists(previous))
        XCTAssertNil(try store.nextExpiry())
    }

    func testThePreviewFallsBackToTheNewestSurvivingMessage() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 1)
        _ = try incomingText("previous survives", at: Self.start - 10000, timer: nil)
        _ = try store.insertOutgoing(conversationID: conversation, body: "secret", quote: nil, timestamp: Self.start)
        let before = try XCTUnwrap(conversations).snapshot(ChatListQuery())
        XCTAssertEqual(before.entries.first { $0.id == conversation }?.latestBody, "secret")

        try store.deleteExpired(now: MessageStore.date(Self.start + 1000))

        let after = try XCTUnwrap(conversations).snapshot(ChatListQuery())
        XCTAssertEqual(after.entries.first { $0.id == conversation }?.latestBody, "previous survives")
    }

    func testAQuoteOfAnotherMessageWithTheSameTimestampIsKept() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 1)
        // An incoming message shares M's timestamp; a reply quoting THAT one must keep its quote.
        let incoming = try incomingText("same instant", at: Self.start, timer: nil)
        _ = try store.insertOutgoing(conversationID: conversation, body: "secret", quote: nil, timestamp: Self.start)
        let reply = try store.insertOutgoing(
            conversationID: conversation,
            body: "re incoming",
            quote: store.quoteReference(messageID: incoming),
            timestamp: Self.start + 5000
        )
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = NULL WHERE id = ?", arguments: [reply])
        }

        try store.deleteExpired(now: MessageStore.date(Self.start + 1000))

        XCTAssertEqual(try column("quote_text", of: reply) as String?, "same instant")
    }
}

extension MessageStoreTimerTests {
    /// Gives `messageID` one stored attachment whose local file is `fileID` (the columns the expiry path reads).
    func storedAttachment(_ fileID: String, of messageID: String) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, local_file, state)
                VALUES (?, 0, 'image/jpeg', 5, 0, ?, ?, 'stored')
                """,
                arguments: [messageID, Data(count: 32), fileID]
            )
        }
    }
}
