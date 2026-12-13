import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-18.2-IOS: the contact profile reads everything from the conversation snapshot — the stored muted flag
/// (`conversations.muted`, v19, written only by `MessageStore.setMuted`), the peer's decrypted profile name and its
/// username — and the live observation re-emits when the flag flips, so the Mute notifications row follows the STORED
/// value, never a local copy.
final class ConversationMuteTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)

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

    private func messages() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func peers() throws -> PeerProfileStore {
        try PeerProfileStore(database: XCTUnwrap(database))
    }

    private func directConversation() throws -> String {
        try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)
    }

    func testANewConversationIsNotMutedAndSetMutedRoundTrips() throws {
        let id = try directConversation()
        let store = try messages()
        XCTAssertFalse(try store.snapshot(conversationID: id).isMuted, "a new conversation starts muted")
        XCTAssertFalse(try store.isMuted(conversationID: id))

        try store.setMuted(true, conversationID: id)
        XCTAssertTrue(try store.snapshot(conversationID: id).isMuted)
        XCTAssertTrue(try store.isMuted(conversationID: id))

        try store.setMuted(false, conversationID: id)
        XCTAssertFalse(try store.snapshot(conversationID: id).isMuted)
    }

    func testMutingAnUnknownConversationThrowsAndWritesNothing() throws {
        let store = try messages()
        XCTAssertThrowsError(try store.setMuted(true, conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.isMuted(conversationID: "missing"))
    }

    func testTheSnapshotCarriesThePeersProfileNameAndUsername() throws {
        let id = try directConversation()
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        )
        try peers.rememberUsername(aci: Self.peer, username: XCTUnwrap(Username("mara.42")))

        let snapshot = try messages().snapshot(conversationID: id)
        XCTAssertEqual(snapshot.profileName, "Mara Okafor")
        XCTAssertEqual(snapshot.username, "mara.42")
    }

    func testUnknownProfileFieldsAreNil() throws {
        let id = try directConversation()
        let snapshot = try messages().snapshot(conversationID: id)
        XCTAssertNil(snapshot.profileName, "an unshared profile name became a row value")
        XCTAssertNil(snapshot.username, "an unknown username became a row value")

        // A peer with only a username: the name row stays hidden.
        try peers().rememberUsername(aci: Self.peer, username: XCTUnwrap(Username("mara.42")))
        let withUsername = try messages().snapshot(conversationID: id)
        XCTAssertNil(withUsername.profileName)
        XCTAssertEqual(withUsername.username, "mara.42")
    }

    func testTheLiveConversationRepublishesWhenTheMutedFlagFlips() async throws {
        let id = try directConversation()
        let store = try messages()
        let initial = expectation(description: "the unmuted snapshot")
        let muted = expectation(description: "the muted snapshot")
        let stream = store.conversation(id)
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, !snapshot.isMuted {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.isMuted {
                    muted.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try store.setMuted(true, conversationID: id)
        await fulfillment(of: [muted], timeout: 5)
        consumer.cancel()
    }
}

/// MSGR-18.2-IOS: `v19_muted` adds `conversations.muted` (NOT NULL, default 0) to existing conversations without
/// touching them, and runs after every shipped migration.
final class MsgrMigrationMutedTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedConversationGainsTheFlagOffAndKeepsItsRow() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v18_extension_notified")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title, blocked) VALUES ('c1', 'direct', 'a', 'Mara', 1)
            """)
            XCTAssertFalse(try db.columns(in: "conversations").contains { $0.name == "muted" })
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM conversations WHERE id = 'c1'"))
            XCTAssertEqual(row["muted"] as Bool?, false, "an upgrade must not mute a conversation")
            XCTAssertEqual(row["title"] as String?, "Mara")
            XCTAssertEqual(row["blocked"] as Bool?, true, "the upgrade lost the block flag")
            let column = try XCTUnwrap(try db.columns(in: "conversations").first { $0.name == "muted" })
            XCTAssertTrue(column.isNotNull)
        }
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-9.4-IOS's v19_backup_last_success is appended after it, then MSGR-18.5-IOS's v20_nicknames, then
        // MSGR-20.5-IOS's v21_in_app_sounds and MSGR-9.5-IOS's v21_backup_paid_media, then MSGR-23.3-IOS's
        // v21_stories, then MSGR-23.6-IOS's v22_story_replies.
        // MSGR-4.27-IOS's v21_notification_lookup is appended after MSGR-23.16-IOS's v23_story_lists.
        // MSGR-23.17-IOS's v24_own_stories follows it.
        // MSGR-19.5-IOS's v25_reaction_notifications follows that.
        // MSGR-29.2-IOS's chat background migrations follow that.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(25)),
            [
                "v17_onboarding", "v18_extension_notified", "v19_muted", "v19_backup_last_success", "v20_nicknames",
                "v21_in_app_sounds", "v21_backup_paid_media", "v21_stories", "v22_story_replies", "v23_story_lists",
                "v21_notification_lookup", "v24_own_stories", "v25_reaction_notifications", "v26_chat_background",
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
}
