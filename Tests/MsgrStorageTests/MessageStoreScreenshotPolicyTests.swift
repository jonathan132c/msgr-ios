import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.10-IOS: the screenshot requirement of a chat as storage keeps it — the two directions, the newest-timestamp
/// rule, the group flag, the lock predicate (fail closed) and what a locked chat shows the chat list and its search.
final class MessageStoreScreenshotPolicyTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let groupID = "00000000-0000-4000-8000-0000000000aa"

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

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func direct() throws -> String {
        try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)
    }

    private func group(blocks: Bool) throws -> String {
        try GroupStore(database: XCTUnwrap(database)).save(
            GroupRecord(id: Self.groupID, key: nil, revision: 1, name: "Tenants", blockScreenshotters: blocks)
        )
    }

    /// Stores the device's Block screenshots preference.
    private func setBlockScreenshots(_ on: Bool) throws {
        let preferences = try PreferencesStore(database: XCTUnwrap(database))
        var current = try preferences.read()
        current.blockScreenshots = on
        try preferences.write(current)
    }

    private func applyPeer(_ on: Bool, at timestamp: Int64, guid: String, in store: MessageStore) throws {
        try store.applyScreenshotPolicy(
            peerAci: Self.peer, on: on, timestamp: timestamp, guid: guid, receivedAt: 1
        )
    }

    // MARK: - Writers

    func testALocalToggleAlwaysTakesEffectWithAStrictlyNewerStamp() throws {
        let id = try direct()
        let store = try store()

        XCTAssertEqual(try store.setOwnScreenshotRequirement(conversationID: id, on: true, timestamp: 100), 100)
        XCTAssertTrue(try store.ownScreenshotRequirement(conversationID: id))
        // A clock behind its own earlier toggle still takes effect, one millisecond past the stored stamp.
        XCTAssertEqual(try store.setOwnScreenshotRequirement(conversationID: id, on: false, timestamp: 50), 101)
        XCTAssertFalse(try store.ownScreenshotRequirement(conversationID: id))
        XCTAssertThrowsError(try store.setOwnScreenshotRequirement(conversationID: "missing", on: true, timestamp: 1)) {
            XCTAssertEqual($0 as? MsgrStorageError, .conversationNotFound)
        }
    }

    func testTheNewestPeerPolicyWinsAndAnEqualOrOlderOneChangesNothing() throws {
        let id = try direct()
        let store = try store()

        try applyPeer(true, at: 200, guid: "a", in: store)
        try applyPeer(false, at: 100, guid: "b", in: store)
        try applyPeer(false, at: 200, guid: "c", in: store)
        XCTAssertTrue(try store.peerScreenshotRequirement(conversationID: id))

        try applyPeer(false, at: 201, guid: "d", in: store)
        XCTAssertFalse(try store.peerScreenshotRequirement(conversationID: id))
        for guid in ["a", "b", "c", "d"] {
            XCTAssertTrue(try store.isProcessed(guid: guid), guid)
        }
    }

    func testTheOwnAndPeerDirectionsAreIndependent() throws {
        let id = try direct()
        let store = try store()
        try store.setOwnScreenshotRequirement(conversationID: id, on: true, timestamp: 10)

        try applyPeer(true, at: 5, guid: "peer", in: store)
        try store.applyOwnScreenshotPolicySync(
            destinationAci: Self.peer, on: false, timestamp: 4, guid: "stale-sync", receivedAt: 1
        )

        XCTAssertTrue(try store.ownScreenshotRequirement(conversationID: id), "an older own sync undid a newer toggle")
        XCTAssertTrue(try store.peerScreenshotRequirement(conversationID: id))
        try store.applyOwnScreenshotPolicySync(
            destinationAci: Self.peer, on: false, timestamp: 11, guid: "sync", receivedAt: 1
        )
        XCTAssertFalse(try store.ownScreenshotRequirement(conversationID: id))
        XCTAssertTrue(try store.peerScreenshotRequirement(conversationID: id), "an own sync cleared the peer's")
    }

    func testAPolicyForAnUnknownAciWritesNothingButItsGuid() throws {
        let store = try store()

        try applyPeer(true, at: 1, guid: "stranger", in: store)

        XCTAssertTrue(try store.isProcessed(guid: "stranger"))
        let count = try XCTUnwrap(database).queue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM conversations")
        }
        XCTAssertEqual(count, 0)
    }

    func testAGroupFlagIsStoredByGroupStoreAndRead() throws {
        let conversationID = try group(blocks: true)
        let groups = try GroupStore(database: XCTUnwrap(database))

        XCTAssertEqual(try groups.group(id: Self.groupID)?.blockScreenshotters, true)
        XCTAssertTrue(try groups.info(conversationID: conversationID, localAci: Self.peer).blockScreenshotters)
        var record = try XCTUnwrap(groups.group(id: Self.groupID))
        record.blockScreenshotters = false
        try groups.save(record)
        XCTAssertFalse(try groups.info(conversationID: conversationID, localAci: Self.peer).blockScreenshotters)
    }

    // MARK: - Lock predicate

    func testTheLockTruthTableForADirectChat() throws {
        let id = try direct()
        let store = try store()
        let message = try insertIncoming(id, body: "hi")

        let table = [(false, false, false), (false, true, false), (true, true, false), (true, false, true)]
        for (requirement, blocks, locked) in table {
            try store.setPeerRequirementForTest(id, requirement)
            try setBlockScreenshots(blocks)
            XCTAssertEqual(
                store.isScreenshotLocked(conversationID: id), locked, "requirement \(requirement) blocks \(blocks)"
            )
            XCTAssertEqual(store.isScreenshotLocked(messageID: message), locked, "message: \(requirement) \(blocks)")
            let snapshot = try store.snapshot(conversationID: id)
            XCTAssertEqual(snapshot.screenshotRequirementApplies, requirement)
        }
    }

    func testTheLockTruthTableForAGroup() throws {
        let id = try group(blocks: true)
        let store = try store()

        try setBlockScreenshots(false)
        XCTAssertTrue(store.isScreenshotLocked(conversationID: id))
        XCTAssertTrue(try store.snapshot(conversationID: id).screenshotRequirementApplies)
        try setBlockScreenshots(true)
        XCTAssertFalse(store.isScreenshotLocked(conversationID: id))

        var record = try XCTUnwrap(GroupStore(database: XCTUnwrap(database)).group(id: Self.groupID))
        record.blockScreenshotters = false
        try GroupStore(database: XCTUnwrap(database)).save(record)
        try setBlockScreenshots(false)
        XCTAssertFalse(store.isScreenshotLocked(conversationID: id), "a group without the flag locked")
    }

    /// Fail closed: a requirement that applies with a missing preference row is locked; an unknown chat is not.
    func testAnUnreadablePreferenceCountsAsLockedAndAnUnknownChatDoesNot() throws {
        let id = try direct()
        let store = try store()
        try store.setPeerRequirementForTest(id, true)
        try setBlockScreenshots(true)
        XCTAssertFalse(store.isScreenshotLocked(conversationID: id))

        try XCTUnwrap(database).queue.write { try $0.execute(sql: "DELETE FROM preferences") }

        XCTAssertTrue(store.isScreenshotLocked(conversationID: id), "an unreadable preference did not lock")
        XCTAssertFalse(store.isScreenshotLocked(conversationID: "missing"))
        XCTAssertFalse(store.isScreenshotLocked(messageID: "missing"))
    }

    // MARK: - Chat list and its search

    func testALockedChatMatchesBySearchOnItsTitleOnly() throws {
        let id = try direct()
        try ConversationStore(database: XCTUnwrap(database)).setTitleForTest(id, "Mara")
        _ = try insertIncoming(id, body: "the secret plan")
        let store = try store()
        try store.setPeerRequirementForTest(id, true)
        let chats = try ConversationStore(database: XCTUnwrap(database))
        try setBlockScreenshots(false)

        func hits(_ search: String) throws -> [String] {
            try chats.snapshot(ChatListQuery(search: search)).entries.map(\.id)
        }
        XCTAssertEqual(try hits("secret"), [], "a locked chat matched its body")
        XCTAssertEqual(try hits("mara"), [id])
        let entry = try XCTUnwrap(chats.snapshot(ChatListQuery()).entries.first)
        XCTAssertTrue(entry.screenshotRequirementApplies)

        try setBlockScreenshots(true)
        XCTAssertEqual(try hits("secret"), [id], "an unlocked chat lost its hit")
    }

    func testAnUnlockedChatKeepsItsSearchHitsAndPreview() throws {
        let id = try direct()
        _ = try insertIncoming(id, body: "the secret plan")
        try setBlockScreenshots(false)
        let chats = try ConversationStore(database: XCTUnwrap(database))

        let entries = try chats.snapshot(ChatListQuery(search: "secret")).entries

        XCTAssertEqual(entries.map(\.id), [id])
        XCTAssertFalse(try XCTUnwrap(entries.first).screenshotRequirementApplies)
    }

    func testALockedChatProducesNoInAppBanner() throws {
        let id = try direct()
        let message = try insertIncoming(id, body: "hi")
        let store = try store()
        XCTAssertNotNil(try store.inAppBannerMessage(messageID: message, localAci: "me", previewsOn: true))
        try store.setPeerRequirementForTest(id, true)
        try setBlockScreenshots(false)

        XCTAssertNil(try store.inAppBannerMessage(messageID: message, localAci: "me", previewsOn: true))
    }

    // MARK: - Helpers

    private func insertIncoming(_ conversationID: String, body: String) throws -> String {
        let id = UUID().uuidString.lowercased()
        try ConversationStore(database: XCTUnwrap(database)).insertMessage(
            NewMessage(
                id: id, conversationID: conversationID, timestamp: 1000, body: body, senderAci: Self.peer,
                direction: .incoming
            )
        )
        return id
    }
}

/// A rising policy timestamp for the helper below (tests run serially on one thread).
private nonisolated(unsafe) var nextStamp: Int64 = 0

private extension MessageStore {
    /// Sets the peer's requirement through the one writer's own path (a policy at a rising timestamp).
    func setPeerRequirementForTest(_ conversationID: String, _ on: Bool) throws {
        let aci = try recipientAci(conversationID: conversationID)
        nextStamp += 1
        try applyScreenshotPolicy(
            peerAci: aci, on: on, timestamp: nextStamp, guid: UUID().uuidString, receivedAt: 1
        )
    }
}

private extension ConversationStore {
    func setTitleForTest(_ id: String, _ title: String) throws {
        try write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: [title, id])
        }
    }
}
