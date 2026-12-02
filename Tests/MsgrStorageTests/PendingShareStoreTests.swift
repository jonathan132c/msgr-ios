import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-28.4-IOS: `PendingShareStore`, the stored form of the share extension's hand-off. A share is written whole or
/// not at all, an unknown conversation writes nothing, and the app's drain can re-run.
final class PendingShareStoreTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        try ConversationStore(database: database)
            .insertConversation(NewConversation(id: "chat", kind: .direct, title: "Mara", recipientAci: Self.aci))
    }

    override func tearDownWithError() throws {
        try? database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let aci = "8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59"

    private func store(now: Int64 = 1000) throws -> PendingShareStore {
        try PendingShareStore(database: XCTUnwrap(database), now: { now })
    }

    func testEveryKindRoundTripsInInsertionOrder() throws {
        let file = AttachmentLocalFile(
            fileID: UUID().uuidString.lowercased(),
            key: Data(repeating: 1, count: 32),
            nonce: Data(repeating: 2, count: 12)
        )
        let written = try store().insert(
            [
                .text("hello"),
                .url("https://example.org/a"),
                .image(file: file, contentType: "image/jpeg", byteCount: 9),
            ],
            conversationID: "chat"
        )

        let pending = try store().pending()
        XCTAssertEqual(pending.map(\.content), [
            .text("hello"), .url("https://example.org/a"), .image(file: file, contentType: "image/jpeg", byteCount: 9),
        ])
        XCTAssertEqual(Set(pending.map(\.id)), Set(written.map(\.id)))
        XCTAssertEqual(pending.map(\.conversationID), ["chat", "chat", "chat"])
        XCTAssertEqual(pending.map(\.createdAt), [1000, 1000, 1000])
        XCTAssertEqual(try store().referencedLocalFileIDs(), [file.fileID])
    }

    func testAnUnknownConversationWritesNothing() throws {
        XCTAssertThrowsError(try store().insert([.text("a"), .text("b")], conversationID: "gone")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertEqual(try store().pending(), [])
    }

    /// MSGR-11.207-IOS (MSGR-28.4-IOS review nit): the picker's `shareTargets` rule — accepted and unblocked — holds at
    /// the write too, so a conversation that became a message request is refused and nothing is written.
    func testAPendingRequestConversationIsRefused() throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET request_state = 'pending' WHERE id = 'chat'")
        }

        XCTAssertThrowsError(try store().insert([.text("a")], conversationID: "chat")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertEqual(try store().pending(), [])
    }

    /// MSGR-11.207-IOS: a conversation blocked after the picker listed it is refused, and nothing is written.
    func testABlockedConversationIsRefused() throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET blocked = 1 WHERE id = 'chat'")
        }

        XCTAssertThrowsError(try store().insert([.text("a"), .text("b")], conversationID: "chat")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertEqual(try store().pending(), [])
    }

    func testDeleteIsIdempotentSoARerunDrainIsANoOp() throws {
        let share = try XCTUnwrap(store().insert([.text("once")], conversationID: "chat").first)

        try store().delete(id: share.id)
        try store().delete(id: share.id)

        XCTAssertEqual(try store().pending(), [])
    }

    func testDeletingTheConversationDropsItsPendingShares() throws {
        try store().insert([.text("x")], conversationID: "chat")
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "DELETE FROM conversations WHERE id = 'chat'")
        }
        XCTAssertEqual(try store().pending(), [])
    }

    func testOlderSharesComeFirst() throws {
        try store(now: 2000).insert([.text("newer")], conversationID: "chat")
        try store(now: 1000).insert([.text("older")], conversationID: "chat")

        XCTAssertEqual(try store().pending().map(\.content), [.text("older"), .text("newer")])
    }
}
