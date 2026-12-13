import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.15-IOS: a peer's fetched profile picture reaches both display surfaces through the production readers — the
/// chat list (`ChatListEntry.avatar`) and the conversation header (`ConversationSnapshot.peerAvatar`) — and both live
/// observations re-emit when a fetch records (or replaces) it. The version token is stored with the fetch, under the
/// same key guard as the rest of it.
final class PeerProfileAvatarTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)
    private static let otherKey = Data(repeating: 0x22, count: 32)
    private static let jpeg = Data("first-picture".utf8)
    private static let newer = Data("second-picture".utf8)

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

    private func peers() throws -> PeerProfileStore {
        try PeerProfileStore(database: XCTUnwrap(database))
    }

    private func conversations() throws -> ConversationStore {
        try ConversationStore(database: XCTUnwrap(database))
    }

    private func messages() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    @discardableResult
    private func record(_ avatar: Data?, version: String?, key: Data = key) throws -> Bool {
        try peers().recordFetch(
            aci: Self.peer,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: avatar, version: version),
            now: 1
        )
    }

    // MARK: - Version token

    func testTheVersionTokenIsStoredWithTheFetchAndOnlyUnderItsKey() throws {
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertNil(try peers.profile(aci: Self.peer)?.profileVersion, "a never-fetched peer has no token")

        XCTAssertTrue(try record(Self.jpeg, version: "tok-1"))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.profileVersion, "tok-1")
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.avatar, Self.jpeg)

        // A fetch made with a key the peer has since replaced records nothing — token included.
        XCTAssertFalse(try record(Self.newer, version: "tok-2", key: Self.otherKey))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.profileVersion, "tok-1")
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.avatar, Self.jpeg)
    }

    // MARK: - Display surfaces

    func testTheChatRowAndTheHeaderCarryThePeersPicture() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)

        XCTAssertNil(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar)
        XCTAssertNil(try messages().snapshot(conversationID: id).peerAvatar, "a picture before any fetch")

        try record(Self.jpeg, version: "tok-1")

        XCTAssertEqual(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar, Self.jpeg)
        XCTAssertEqual(try messages().snapshot(conversationID: id).peerAvatar, Self.jpeg)
    }

    /// A group never carries a PEER's picture; its own photo (MSGR-6.16-IOS) comes only from its `groups` row.
    func testAGroupAndNoteToSelfNeverCarryAPicture() throws {
        let conversations = try conversations()
        try conversations.insertConversation(NewConversation(id: "g1", kind: .group, title: "Tenants"))
        try conversations.insertConversation(NewConversation(id: "n1", kind: .noteToSelf, title: "Note to Self"))
        // A peer_profiles row whose aci happens to match nothing a group or note to self points at.
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        try record(Self.jpeg, version: "tok-1")

        let entries = try conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.filter { $0.avatar != nil }.map(\.id), [])
        XCTAssertNil(try messages().snapshot(conversationID: "g1").peerAvatar)
    }

    func testARemovedPictureLeavesBothSurfacesWithoutOne() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        try record(Self.jpeg, version: "tok-1")
        try record(nil, version: "tok-2")

        XCTAssertNil(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar)
        XCTAssertNil(try messages().snapshot(conversationID: id).peerAvatar)
    }

    // MARK: - Token, not BLOB

    /// The chat list and the header select the picture's token (version + length), not its BLOB: with the token
    /// unchanged the bytes come from the database's `PeerAvatarCache` — proven by swapping the stored BLOB behind the
    /// cache's back (same length, same version) and still reading the first bytes — and a new version reloads them.
    func testTheReadsSelectTheTokenAndLoadTheBytesOnlyWhenItChanges() throws {
        let database = try XCTUnwrap(database)
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let first = Data("picture-AAAA".utf8)
        let swapped = Data("picture-BBBB".utf8)
        try record(first, version: "tok-1")
        XCTAssertEqual(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar, first)

        try database.queue.write { db in
            try db.execute(sql: "UPDATE peer_profiles SET avatar = ? WHERE aci = ?", arguments: [swapped, Self.peer])
        }
        XCTAssertEqual(
            try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar,
            first,
            "the read loaded the BLOB although its token did not change"
        )
        XCTAssertEqual(try messages().snapshot(conversationID: id).peerAvatar, first)

        try record(swapped, version: "tok-2")
        XCTAssertEqual(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.avatar, swapped)
        XCTAssertEqual(try messages().snapshot(conversationID: id).peerAvatar, swapped)
    }

    /// A picture stored without a version token (fetched before `v16_profile_versions`) is never served from the cache.
    func testAPictureWithoutAVersionIsReadEveryTime() throws {
        let database = try XCTUnwrap(database)
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let first = Data("picture-AAAA".utf8)
        let swapped = Data("picture-BBBB".utf8)
        try record(first, version: nil)
        XCTAssertEqual(try messages().snapshot(conversationID: id).peerAvatar, first)
        try database.queue.write { db in
            try db.execute(sql: "UPDATE peer_profiles SET avatar = ? WHERE aci = ?", arguments: [swapped, Self.peer])
        }
        XCTAssertEqual(try messages().snapshot(conversationID: id).peerAvatar, swapped)
    }

    // MARK: - Live observations

    /// The chat list's `ValueObservation` reads `peer_profiles` (the row's picture subquery), so a fetch recorded by
    /// another writer re-emits the row with its new bytes — first the picture, then its replacement. Red before
    /// MSGR-2.15-IOS: the query never read `peer_profiles`, so no snapshot ever carried the picture.
    func testTheLiveChatListRepublishesTheRowWhenAPictureIsFetchedOrChanged() async throws {
        let conversations = try conversations()
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the row without a picture")
        let first = expectation(description: "the fetched picture")
        let replaced = expectation(description: "the changed picture")
        let stream = conversations.chatList(ChatListQuery())
        let jpeg = Self.jpeg
        let newer = Self.newer
        let consumer = Task {
            var sawInitial = false
            var sawFirst = false
            for try await snapshot in stream {
                let avatar = snapshot.entries.first { $0.id == id }?.avatar
                if !sawInitial, avatar == nil {
                    sawInitial = true
                    initial.fulfill()
                } else if !sawFirst, avatar == jpeg {
                    sawFirst = true
                    first.fulfill()
                } else if avatar == newer {
                    replaced.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try record(Self.jpeg, version: "tok-1")
        await fulfillment(of: [first], timeout: 5)
        try record(Self.newer, version: "tok-2")
        await fulfillment(of: [replaced], timeout: 5)
        consumer.cancel()
    }

    func testTheLiveConversationRepublishesTheHeaderWhenAPictureIsFetched() async throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the header without a picture")
        let fetched = expectation(description: "the header with the picture")
        let store = try messages()
        let stream = store.conversation(id)
        let jpeg = Self.jpeg
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, snapshot.peerAvatar == nil {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.peerAvatar == jpeg {
                    fetched.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try record(Self.jpeg, version: "tok-1")
        await fulfillment(of: [fetched], timeout: 5)
        consumer.cancel()
    }
}

/// MSGR-2.15-IOS: `v16_profile_versions` adds `peer_profiles.profile_version` (TEXT, nullable) to a database that
/// already holds fetched profiles, keeping every existing value, and follows every shipped migration.
final class MsgrMigrationV16Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedDatabaseKeepsEveryPeerProfileAndGainsANullVersion() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v15_folder_index")
        try queue.write { db in
            XCTAssertFalse(try db.columns(in: "peer_profiles").map(\.name).contains("profile_version"))
            try db.execute(
                sql: """
                INSERT INTO peer_profiles (aci, profile_key, name, avatar, fetched_at, needs_fetch)
                VALUES ('p1', zeroblob(32), 'Mara', X'FFD8FFE0', 42, 0)
                """
            )
        }
        let before = try queue.read { db in try Row.fetchOne(db, sql: "SELECT * FROM peer_profiles") }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let column = try XCTUnwrap(try db.columns(in: "peer_profiles").first { $0.name == "profile_version" })
            XCTAssertEqual(column.type, "TEXT")
            XCTAssertFalse(column.isNotNull)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM peer_profiles"))
            let kept = try XCTUnwrap(before)
            for name in kept.columnNames {
                XCTAssertEqual(row[name] as DatabaseValue, kept[name] as DatabaseValue, "\(name) changed")
            }
            XCTAssertNil(row["profile_version"] as String?, "an existing profile invented a token")
        }
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-7.5-IOS's v16_account_state, then MSGR-2.12-IOS's v16_contact_names, then MSGR-4.19-IOS's
        // v17_onboarding, then MSGR-4.21-IOS's v18_extension_notified, MSGR-18.2-IOS's v19_muted and MSGR-9.4-IOS's
        // v19_backup_last_success, are appended after it.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(29)),
            [
                "v15_folder_index", "v16_profile_versions", "v16_account_state", "v16_contact_names", "v17_onboarding",
                "v18_extension_notified", "v19_muted", "v19_backup_last_success", "v20_nicknames",
                "v21_in_app_sounds",
                "v21_backup_paid_media", "v21_stories", "v22_story_replies", "v23_story_lists",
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
