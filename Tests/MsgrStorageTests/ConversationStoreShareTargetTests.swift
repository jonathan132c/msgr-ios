import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.209-IOS: `ConversationStore.shareTarget(id:)`, the one-row read an accepted send's donation checks, answers
/// exactly what `shareTargets()` lists for that id — accepted and unblocked, the same title — and nil for a blocked
/// conversation, a message request or an unknown id.
final class ConversationStoreShareTargetTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        let conversations = ConversationStore(database: database)
        for (index, id) in ["accepted", "untitled", "blocked", "request"].enumerated() {
            try conversations.insertConversation(
                NewConversation(
                    id: id,
                    kind: .direct,
                    title: id == "untitled" ? nil : "Chat \(id)",
                    recipientAci: "8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a5\(index)"
                )
            )
        }
        try database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET blocked = 1 WHERE id = 'blocked'")
            try db.execute(sql: "UPDATE conversations SET request_state = 'pending' WHERE id = 'request'")
        }
    }

    override func tearDownWithError() throws {
        try? database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> ConversationStore {
        try ConversationStore(database: XCTUnwrap(database))
    }

    func testAnAcceptedUnblockedConversationIsItsShareTarget() throws {
        XCTAssertEqual(try store().shareTarget(id: "accepted"), ShareTarget(id: "accepted", title: "Chat accepted"))
        XCTAssertEqual(try store().shareTarget(id: "untitled"), ShareTarget(id: "untitled", title: nil))
    }

    func testABlockedConversationIsNoShareTarget() throws {
        XCTAssertNil(try store().shareTarget(id: "blocked"))
    }

    func testAMessageRequestIsNoShareTarget() throws {
        XCTAssertNil(try store().shareTarget(id: "request"))
    }

    func testAnUnknownIDIsNoShareTarget() throws {
        XCTAssertNil(try store().shareTarget(id: "gone"))
    }

    /// The eligibility rule is stated once: for every id, the one-row read equals the full list's entry.
    func testTheOneRowReadMatchesTheShareTargetsList() throws {
        let listed = try store().shareTargets()
        XCTAssertEqual(Set(listed.map(\.id)), ["accepted", "untitled"])
        for id in ["accepted", "untitled", "blocked", "request", "gone"] {
            XCTAssertEqual(try store().shareTarget(id: id), listed.first { $0.id == id }, id)
        }
    }
}
