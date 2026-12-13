import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-29.2-IOS: a conversation's chat background lives in `chat_background_photos` (v29), written only by
/// `MessageStore.setChatBackground`, read into the conversation snapshot so the screen follows the STORED value, scoped
/// to its one conversation, and still there after the database is closed and reopened (an app kill + relaunch).
final class MessageStoreChatBackgroundTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let otherPeer = "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"
    private static let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0xFF, 0xD9])

    private var directory: URL?
    private var keychain = InMemoryKeychain()
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        keychain = InMemoryKeychain()
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: keychain)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func messages() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func conversation(_ aci: String = peer) throws -> String {
        try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: aci)
    }

    func testANewConversationHasTheDefaultBackgroundAndSetRoundTrips() throws {
        let id = try conversation()
        let store = try messages()
        XCTAssertNil(try store.snapshot(conversationID: id).chatBackground, "a new conversation has a photo background")
        XCTAssertNil(try store.chatBackground(conversationID: id))

        try store.setChatBackground(Self.photo, conversationID: id)

        XCTAssertEqual(try store.chatBackground(conversationID: id), Self.photo)
        XCTAssertEqual(try store.snapshot(conversationID: id).chatBackground, Self.photo)
        try XCTUnwrap(database).queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(
                db, sql: "SELECT chat_background FROM conversations WHERE id = ?", arguments: [id]
            ))
            XCTAssertNil(row["chat_background"] as Data?, "Draft updates would repack the wallpaper")
        }
    }

    func testRemovingRestoresTheDefaultBackground() throws {
        let id = try conversation()
        let store = try messages()
        try store.setChatBackground(Self.photo, conversationID: id)

        try store.setChatBackground(nil, conversationID: id)

        XCTAssertNil(try store.chatBackground(conversationID: id), "remove left the photo stored")
        XCTAssertNil(try store.snapshot(conversationID: id).chatBackground)
    }

    func testAnUnknownConversationThrowsAndWritesNothing() throws {
        let store = try messages()
        XCTAssertThrowsError(try store.setChatBackground(Self.photo, conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.setChatBackground(nil, conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.chatBackground(conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
    }

    func testABackgroundBelongsToItsConversationOnly() throws {
        let first = try conversation()
        let second = try conversation(Self.otherPeer)
        let store = try messages()

        try store.setChatBackground(Self.photo, conversationID: first)

        XCTAssertEqual(try store.snapshot(conversationID: first).chatBackground, Self.photo)
        XCTAssertNil(try store.snapshot(conversationID: second).chatBackground, "the photo leaked into another chat")
        XCTAssertNil(try store.chatBackground(conversationID: second))
    }

    /// The AC4 reload: the bytes are persisted in the encrypted file, so closing the database (the app killed) and
    /// opening the SAME file with the SAME key (relaunched) reads them back into the snapshot.
    func testTheBackgroundSurvivesClosingAndReopeningTheDatabase() throws {
        let id = try conversation()
        try messages().setChatBackground(Self.photo, conversationID: id)
        try database?.close()
        database = nil

        let reopened = try MsgrDatabase.open(at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: keychain)
        database = reopened
        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [], "the same store, nothing to migrate")

        XCTAssertEqual(try MessageStore(database: reopened).snapshot(conversationID: id).chatBackground, Self.photo)
    }

    func testTheLiveConversationRepublishesWhenTheBackgroundChanges() async throws {
        let id = try conversation()
        let store = try messages()
        let initial = expectation(description: "the default-background snapshot")
        let applied = expectation(description: "the photo-background snapshot")
        let stream = store.conversation(id)
        // The closure captures no `Self` (a non-Sendable XCTestCase metatype): Xcode 26's region-based isolation
        // checker rejects that capture outright, so the applied value is compared after the stream fires.
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, snapshot.chatBackground == nil {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.chatBackground != nil {
                    applied.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try store.setChatBackground(Self.photo, conversationID: id)
        await fulfillment(of: [applied], timeout: 5)
        consumer.cancel()
        XCTAssertEqual(try store.snapshot(conversationID: id).chatBackground, Self.photo)
    }

    func testLiveSnapshotReadsBackgroundOnlyWhenItChanges() async throws {
        let database = try XCTUnwrap(database)
        let id = try conversation()
        let store = try messages()
        let photo = Self.photo
        let replacement = Data(photo.reversed())
        try store.setChatBackground(photo, conversationID: id)

        let recorder = recordStatements(in: database)
        defer { database.queue.inDatabase { db in db.trace(nil) } }

        let initial = expectation(description: "the stored background on open")
        let message = expectation(description: "the new message alongside the same background")
        let replaced = expectation(description: "the replacement background of the same byte length")
        let removed = expectation(description: "the default background after removal")
        let stream = store.conversation(id)
        let consumer = Task {
            for try await snapshot in stream {
                switch snapshot.chatBackground {
                case photo where snapshot.messages.isEmpty: initial.fulfill()
                case photo: message.fulfill()
                case replacement: replaced.fulfill()
                case nil:
                    removed.fulfill()
                    return
                default: break
                }
            }
        }
        defer { consumer.cancel() }

        func backgroundReadCount() -> Int {
            recorder.statements.count {
                $0.contains("c.chat_background,") || $0.hasPrefix("SELECT chat_background FROM ")
            }
        }

        await fulfillment(of: [initial], timeout: 5)
        _ = try store.insertOutgoing(conversationID: id, body: "hello", quote: nil, timestamp: 1)
        await fulfillment(of: [message], timeout: 5)
        XCTAssertEqual(backgroundReadCount(), 1, "a new message re-read the unchanged photo")

        try store.setChatBackground(replacement, conversationID: id)
        await fulfillment(of: [replaced], timeout: 5)
        try store.setChatBackground(nil, conversationID: id)
        await fulfillment(of: [removed], timeout: 5)
        consumer.cancel()
        try await consumer.value
        XCTAssertEqual(backgroundReadCount(), 2, "only opening and replacing a photo should read its bytes")
    }

    func testSnapshotReadsTheRevisionFromACoveringIndex() throws {
        let database = try XCTUnwrap(database)
        let id = try conversation()
        let recorder = recordStatements(in: database)
        defer { database.queue.inDatabase { db in db.trace(nil) } }
        _ = try messages().snapshot(conversationID: id)

        let query = try XCTUnwrap(recorder.statements.first { $0.hasPrefix("SELECT c.id, c.kind, c.title") })
        let plan = try database.queue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + query, arguments: [id]).map { $0["detail"] as String }
        }
        XCTAssertTrue(plan.contains { $0.contains("COVERING INDEX chat_background_revisions") }, plan.joined())
    }

    private func recordStatements(in database: MsgrDatabase) -> StatementRecorder {
        let recorder = StatementRecorder()
        database.queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event {
                    recorder.record(statement.sql)
                }
            }
        }
        return recorder
    }
}

/// MSGR-29.2-IOS: upgrades keep the conversation, its default or stored background, and any existing revision.
final class MsgrMigrationChatBackgroundTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testItFollowsEveryShippedMigration() {
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(13)),
            [
                "v25_reaction_notifications",
                "v26_chat_background",
                "v27_chat_background_revision",
                "v28_chat_background_index",
                "v29_chat_background_photos",
                "v30_pending_shares",
                "v31_pending_shares_conversation",
                "v32_group_avatar",
                "v33_group_wipe",
                "v34_own_story_videos",
                "v35_direct_disbands",
                "v36_screenshot_policy",
                "v34_peer_screenshot_flag",
            ]
        )
    }

    func testAnUpgradedConversationKeepsItsRowAndTheDefaultBackground() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v25_reaction_notifications")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title, muted) VALUES ('c1', 'direct', 'a', 'Mara', 1)
            """)
            XCTAssertFalse(try db.columns(in: "conversations").contains { $0.name == "chat_background" })
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM conversations WHERE id = 'c1'"))
            XCTAssertNil(row["chat_background"] as Data?, "an upgrade must not invent a background")
            XCTAssertNil(row["chat_background_revision"] as String?, "the default has no photo revision")
            XCTAssertEqual(row["title"] as String?, "Mara")
            XCTAssertEqual(row["muted"] as Bool?, true, "the upgrade lost the muted flag")
            let column = try XCTUnwrap(try db.columns(in: "conversations").first { $0.name == "chat_background" })
            XCTAssertFalse(column.isNotNull)
        }
    }

    func testAConversationAlreadyOnV26KeepsItsPhoto() throws {
        let photo = Self.photo
        let queue = try v26Database(photo: photo)
        try MsgrMigrations.migrator.migrate(queue)

        let snapshot = try queue.read { db in try MessageStore.fetchSnapshot(db, "c1") }
        XCTAssertEqual(snapshot?.chatBackground, photo)
    }

    func testAV26DatabaseWithARevisionKeepsIt() throws {
        let photo = Self.photo
        let queue = try v26Database(photo: photo, revision: "existing-revision")
        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let revision = try String.fetchOne(
                db, sql: "SELECT chat_background_revision FROM conversations WHERE id = 'c1'"
            )
            XCTAssertEqual(revision, "existing-revision")
            XCTAssertEqual(try MessageStore.fetchSnapshot(db, "c1")?.chatBackground, photo)
            XCTAssertNil(try Data.fetchOne(db, sql: "SELECT chat_background FROM conversations WHERE id = 'c1'"))
        }
    }

    private static let photo = Data([0xFF, 0xD8, 0xFF, 0xD9])

    private func v26Database(photo: Data, revision: String? = nil) throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        let migrator = MsgrMigrations.migrator
        try migrator.migrate(queue, upTo: "v25_reaction_notifications")
        try queue.write { db in
            // Recreate the original v26 schema and record that the migration has already run.
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN chat_background BLOB")
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v26_chat_background')")
            try db.execute(
                sql: """
                INSERT INTO conversations (id, kind, recipient_aci, title, chat_background)
                VALUES ('c1', 'direct', 'a', 'Mara', ?)
                """,
                arguments: [photo]
            )
            if let revision {
                try db.execute(sql: "ALTER TABLE conversations ADD COLUMN chat_background_revision TEXT")
                try db.execute(
                    sql: "UPDATE conversations SET chat_background_revision = ? WHERE id = 'c1'",
                    arguments: [revision]
                )
            }
        }
        return queue
    }
}
