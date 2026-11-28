import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-29.2-IOS: a conversation's chat background lives in `conversations.chat_background` (v26), written only by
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
}

/// MSGR-29.2-IOS: `v26_chat_background` adds the nullable `conversations.chat_background` after every shipped
/// migration; an upgraded conversation keeps its row and the default background.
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
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v26_chat_background")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(2)), ["v25_reaction_notifications", "v26_chat_background"]
        )
    }

    /// Red before the migration exists: `upTo: "v26_chat_background"` names no migration.
    func testAnUpgradedConversationKeepsItsRowAndTheDefaultBackground() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v25_reaction_notifications")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title, muted) VALUES ('c1', 'direct', 'a', 'Mara', 1)
            """)
            XCTAssertFalse(try db.columns(in: "conversations").contains { $0.name == "chat_background" })
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v26_chat_background")

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM conversations WHERE id = 'c1'"))
            XCTAssertNil(row["chat_background"] as Data?, "an upgrade must not invent a background")
            XCTAssertEqual(row["title"] as String?, "Mara")
            XCTAssertEqual(row["muted"] as Bool?, true, "the upgrade lost the muted flag")
            let column = try XCTUnwrap(try db.columns(in: "conversations").first { $0.name == "chat_background" })
            XCTAssertFalse(column.isNotNull)
        }
    }
}
