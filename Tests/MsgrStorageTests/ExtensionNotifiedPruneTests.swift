import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.86-IOS: `extension_notified` (v18) gains no timestamp, so `pruneExtensionNotified` bounds it by the messages
/// it describes — a marker whose message is gone is deleted, a marker of a stored message stays and still answers.
final class ExtensionNotifiedPruneTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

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

    func testPruneDeletesMarkersOfGoneMessagesAndKeepsStoredOnes() throws {
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let conversation = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: UUID().uuidString)
        let kept = try messages.insertOutgoing(conversationID: conversation, body: "kept", quote: nil, timestamp: 1000)
        let gone = try messages.insertOutgoing(conversationID: conversation, body: "gone", quote: nil, timestamp: 2000)
        let neverStored = UUID().uuidString
        try messages.markExtensionNotified(messageIDs: [kept, gone, neverStored])
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [gone])
        }

        try messages.pruneExtensionNotified()

        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM extension_notified", []), 1)
        XCTAssertTrue(try messages.wasExtensionNotified(messageID: kept), "a stored message's marker was pruned")
        XCTAssertFalse(try messages.wasExtensionNotified(messageID: gone), "a deleted message's marker survived")
        XCTAssertFalse(try messages.wasExtensionNotified(messageID: neverStored), "an orphan marker survived")
    }

    func testPruneKeepsAMarkerForAnUppercaseStoredMessageID() throws {
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let conversation = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: UUID().uuidString)
        let kept = "A1B2C3D4-1111-2222-3333-444455556666"
        try messages.insertOutgoingText(
            conversationID: conversation, body: "kept", quote: nil, timestamp: 1000, messageID: kept
        )
        try messages.markExtensionNotified(messageIDs: [kept])

        try messages.pruneExtensionNotified()

        XCTAssertTrue(try messages.wasExtensionNotified(messageID: kept), "the prune compared ids case-sensitively")
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM extension_notified", []), 1)
    }
}
