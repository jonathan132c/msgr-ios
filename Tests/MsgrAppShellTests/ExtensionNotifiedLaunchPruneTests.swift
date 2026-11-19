import Foundation
@testable import MsgrAppShell
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.86-IOS: the production launch open (`AppEnvironment.openSharedStore`) prunes the Notification Service
/// Extension's markers whose message is gone, so `extension_notified` never grows past the messages it describes, and
/// keeps every marker of a stored message (the app must still suppress its duplicate banner).
final class ExtensionNotifiedLaunchPruneTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionNotifiedLaunchPruneTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheLaunchOpenPrunesMarkersOfGoneMessagesOnly() throws {
        let container = try XCTUnwrap(directory).appendingPathComponent("container", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain()
        let store = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: container))
        // An earlier process: one message to keep, one since deleted, and one expiring at the next launch.
        let earlier = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: container), keychain: keychain)
        let messages = MessageStore(database: earlier)
        let conversation = try ConversationStore(database: earlier)
            .openOrCreateDirectConversation(aci: UUID().uuidString)
        let kept = try messages.insertOutgoing(conversationID: conversation, body: "kept", quote: nil, timestamp: 1000)
        let gone = try messages.insertOutgoing(conversationID: conversation, body: "gone", quote: nil, timestamp: 2000)
        try messages.setLocalTimer(conversationID: conversation, seconds: 1, timestamp: 3000)
        let expiring = try messages.insertOutgoing(
            conversationID: conversation, body: "expiring", quote: nil, timestamp: 4000
        )
        try messages.markExtensionNotified(messageIDs: [kept, gone, expiring])
        try earlier.queue.write { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [gone])
        }
        try earlier.close()

        let database = try AppEnvironment.openSharedStore(
            root: container,
            legacyRoot: nil,
            keychain: keychain,
            attachmentStore: store,
            now: { Date(timeIntervalSince1970: 5) }
        )
        defer { try? database.close() }

        let reopened = MessageStore(database: database)
        XCTAssertFalse(
            try reopened.wasExtensionNotified(messageID: gone),
            "the launch open left a marker whose message is gone"
        )
        XCTAssertFalse(
            try reopened.wasExtensionNotified(messageID: expiring),
            "the marker of a message expired during this launch survived; pruning must follow expiry"
        )
        XCTAssertTrue(try reopened.wasExtensionNotified(messageID: kept), "a stored message's marker was pruned")
        XCTAssertFalse(
            try reopened.snapshot(conversationID: conversation).messages.contains { $0.id == expiring },
            "the expiry purge must remove the expiring message before pruning its marker"
        )
        let remaining = try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM extension_notified")
        }
        XCTAssertEqual(remaining, 1, "only the stored message's marker should remain")
    }

    /// MSGR-11.86-IOS: time advances during the real database open, after legacy migration. Sampling the cutoff at
    /// entry (or before opening) leaves an expired body and its quoted copy visible in the first snapshot.
    func testLaunchPurgesMessagesThatExpireWhileTheDatabaseOpens() throws {
        let base = try XCTUnwrap(directory)
        let legacy = base.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let container = base.appendingPathComponent("container", isDirectory: true)
        for root in [legacy, container] {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let keychain = InMemoryKeychain()
        let store = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: container))
        let earlier = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: legacy), keychain: keychain)
        let seeded = try LaunchExpiryMessages(database: earlier)
        XCTAssertEqual(try MessageStore(database: earlier).nextExpiry(), Date(timeIntervalSince1970: 5))
        let snapshotBeforeOpen = try MessageStore(database: earlier).snapshot(conversationID: seeded.conversationID)
        let quotedBeforeOpen = try XCTUnwrap(snapshotBeforeOpen.messages.first { $0.id == seeded.reply })
        XCTAssertEqual(quotedBeforeOpen.quote?.text, "expires during open")
        try earlier.close()

        let clock = DatabaseOpeningClock(
            keychain: keychain,
            beforeOpen: Date(timeIntervalSince1970: 4),
            duringOpen: Date(timeIntervalSince1970: 6)
        )
        XCTAssertEqual(clock.now(), Date(timeIntervalSince1970: 4))
        let database = try AppEnvironment.openSharedStore(
            root: container,
            legacyRoot: legacy,
            keychain: clock,
            attachmentStore: store,
            now: { clock.now() }
        )
        defer { try? database.close() }

        XCTAssertEqual(clock.now(), Date(timeIntervalSince1970: 6), "the real open must advance the clock")
        let reopened = MessageStore(database: database)
        let snapshot = try reopened.snapshot(conversationID: seeded.conversationID)
        XCTAssertFalse(
            snapshot.messages.contains { $0.id == seeded.expiring }, "an expired body reached the first snapshot"
        )
        let quotedAfterOpen = try XCTUnwrap(snapshot.messages.first { $0.id == seeded.reply })
        XCTAssertNil(quotedAfterOpen.quote, "the first snapshot still exposes a quote of the expired body")
        XCTAssertTrue(snapshot.messages.contains { $0.id == seeded.live }, "a message expiring after open was deleted")
        XCTAssertFalse(try reopened.wasExtensionNotified(messageID: seeded.expiring))
        XCTAssertTrue(try reopened.wasExtensionNotified(messageID: seeded.live))
        XCTAssertEqual(try reopened.nextExpiry(), Date(timeIntervalSince1970: 8))
    }
}

private struct LaunchExpiryMessages {
    let conversationID: String
    let expiring: String
    let live: String
    let reply: String

    init(database: MsgrDatabase) throws {
        let messages = MessageStore(database: database)
        conversationID = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: UUID().uuidString)
        try messages.setLocalTimer(conversationID: conversationID, seconds: 1, timestamp: 3000)
        expiring = try messages.insertOutgoing(
            conversationID: conversationID, body: "expires during open", quote: nil, timestamp: 4000
        )
        live = try messages.insertOutgoing(
            conversationID: conversationID, body: "still live", quote: nil, timestamp: 7000
        )
        try messages.setLocalTimer(conversationID: conversationID, seconds: 0, timestamp: 8000)
        reply = try messages.insertOutgoing(
            conversationID: conversationID,
            body: "reply",
            quote: messages.quoteReference(messageID: expiring),
            timestamp: 9000
        )
        try messages.markExtensionNotified(messageIDs: [expiring, live])
    }
}

/// Advances time on the `dbKey` read inside the real `MsgrDatabase.open`, without waiting on a wall clock.
/// `@unchecked Sendable`: the lock guards the only mutable state, the date; the wrapped keychain is thread-safe.
private final class DatabaseOpeningClock: KeychainStoring, @unchecked Sendable {
    private let keychain: InMemoryKeychain
    private let lock = NSLock()
    private let duringOpen: Date
    private var date: Date

    init(keychain: InMemoryKeychain, beforeOpen: Date, duringOpen: Date) {
        self.keychain = keychain
        date = beforeOpen
        self.duringOpen = duringOpen
    }

    func now() -> Date {
        lock.withLock { date }
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try keychain.set(data, account: account)
    }

    func get(account: String) throws(KeychainError) -> Data? {
        if account == KeychainItem.dbKey.rawValue {
            lock.withLock { date = duringOpen }
        }
        return try keychain.get(account: account)
    }

    func delete(account: String) throws(KeychainError) {
        try keychain.delete(account: account)
    }
}
