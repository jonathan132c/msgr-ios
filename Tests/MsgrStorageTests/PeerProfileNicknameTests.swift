import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-18.5-IOS: the private nickname is the FIRST display-name source. A local change is stored with its timestamp,
/// retitles every surface in the same transaction and is queued once for the account's other devices; removing it
/// falls back to the profile name / username (or "Unknown"); a synced change applies only when strictly newer and is
/// never queued; and no exporter carries the nickname.
final class PeerProfileNicknameTests: XCTestCase {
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

    private func read<T>(_ body: (Database) throws -> T) throws -> T {
        try XCTUnwrap(database).queue.read(body)
    }

    private func title(_ conversationID: String) throws -> String? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = ?", arguments: [conversationID])
        }
    }

    private func peers() throws -> PeerProfileStore {
        try PeerProfileStore(database: XCTUnwrap(database))
    }

    private func outbox() throws -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: "SELECT kind || ':' || COALESCE(target_author_aci, '') FROM account_state_outbox ORDER BY id"
            )
        }
    }

    /// A direct chat with Mara Okafor (decrypted profile name) and her username.
    private func maraChat() throws -> String {
        let id = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(
            aci: Self.peer,
            knownUsername: Username("mara.42")
        )
        let store = try peers()
        try store.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertTrue(try store.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        ))
        XCTAssertEqual(try title(id), "Mara Okafor")
        return id
    }

    func testANicknameRetitlesEverySurfaceAndIsQueuedOnce() throws {
        let id = try maraChat()
        let mars = try XCTUnwrap(ContactNickname(" Mars "))

        let stamped = try peers().setNickname(conversationID: id, nickname: mars, now: 1000)

        XCTAssertEqual(stamped, 1000)
        XCTAssertEqual(try title(id), "Mars")
        let messages = try MessageStore(database: XCTUnwrap(database))
        let snapshot = try messages.snapshot(conversationID: id)
        XCTAssertEqual(snapshot.title, "Mars")
        XCTAssertEqual(snapshot.nickname, "Mars")
        XCTAssertEqual(snapshot.profileName, "Mara Okafor")
        let chatList = try ConversationStore(database: XCTUnwrap(database)).snapshot(ChatListQuery())
        XCTAssertEqual(chatList.entries.first { $0.id == id }?.title, "Mars")
        XCTAssertEqual(try peers().profile(aci: Self.peer)?.displayName, "Mars")
        XCTAssertEqual(try outbox(), ["nickname:\(Self.peer)"])

        // A second change supersedes the unsent first: still one queued row, stamped strictly newer.
        let second = try peers().setNickname(conversationID: id, nickname: ContactNickname("Marz"), now: 900)
        XCTAssertEqual(second, 1001, "a local change must be strictly newer than the stored one")
        XCTAssertEqual(try outbox(), ["nickname:\(Self.peer)"])
        let pending = try AccountStateStore(database: XCTUnwrap(database)).pendingPublications(now: 2000)
        XCTAssertTrue(pending.contains { publication in
            if case let .nickname(_, aci, nickname, timestamp) = publication {
                return aci == Self.peer && nickname == "Marz" && timestamp == 1001
            }
            return false
        }, "\(pending)")
    }

    func testRemovingTheNicknameFallsBackToTheProfileNameThenTheUsername() throws {
        let id = try maraChat()
        try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: 1000)
        XCTAssertEqual(try title(id), "Mars")

        try peers().setNickname(conversationID: id, nickname: nil, now: 2000)

        XCTAssertEqual(try title(id), "Mara Okafor", "the removal left the nickname as the title")
        let profile = try XCTUnwrap(peers().profile(aci: Self.peer))
        XCTAssertNil(profile.nickname)
        XCTAssertEqual(profile.nicknameUpdatedAt, 2000, "a removal keeps its timestamp")
        let pending = try AccountStateStore(database: XCTUnwrap(database)).pendingPublications(now: 3000)
        XCTAssertTrue(pending.contains { publication in
            if case let .nickname(_, _, nickname, timestamp) = publication {
                return nickname.isEmpty && timestamp == 2000
            }
            return false
        }, "the removal must publish \"\"")
    }

    func testRemovingTheOnlyKnownNameLeavesNoNicknameTitle() throws {
        let id = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)
        XCTAssertNil(try title(id))
        try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: 1000)
        XCTAssertEqual(try title(id), "Mars")

        try peers().setNickname(conversationID: id, nickname: nil, now: 2000)

        XCTAssertNil(try title(id), "the removed nickname stayed the title")
    }

    func testNotificationAndCallTitlesFollowSetAndRemoval() throws {
        let id = try maraChat()
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let messageID = try messages.insertOutgoing(conversationID: id, body: "hello", quote: nil, timestamp: 1)

        try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: 1000)
        XCTAssertEqual(try messages.notificationTitle(messageID: messageID), "Mars")
        XCTAssertEqual(try messages.directConversationSummary(aci: Self.peer)?.title, "Mars")

        try peers().setNickname(conversationID: id, nickname: nil, now: 2000)
        XCTAssertEqual(try messages.notificationTitle(messageID: messageID), "Mara Okafor")
        XCTAssertEqual(try messages.directConversationSummary(aci: Self.peer)?.title, "Mara Okafor")
    }

    func testAnExhaustedTimestampFailsWithoutCrashingOrChangingState() throws {
        let id = try maraChat()
        try XCTUnwrap(database).queue.write { db in
            XCTAssertTrue(try PeerProfileStore.applySyncedNickname(
                db, aci: Self.peer, nickname: "Mars", timestamp: Int64.max
            ))
        }

        XCTAssertThrowsError(try peers().setNickname(conversationID: id, nickname: nil, now: 1000)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertEqual(try title(id), "Mars")
        XCTAssertEqual(try peers().profile(aci: Self.peer)?.nicknameUpdatedAt, Int64.max)
        XCTAssertEqual(try outbox(), [])
    }

    func testASyncedChangeAppliesOnlyWhenStrictlyNewerAndIsNeverQueued() throws {
        let id = try maraChat()
        let database = try XCTUnwrap(database)
        func apply(_ nickname: String, _ timestamp: Int64) throws -> Bool {
            try database.queue.write { db in
                try PeerProfileStore.applySyncedNickname(db, aci: Self.peer, nickname: nickname, timestamp: timestamp)
            }
        }
        XCTAssertTrue(try apply("Mars", 2000))
        XCTAssertEqual(try title(id), "Mars")
        XCTAssertFalse(try apply("Zed", 2000), "an equal timestamp won (a larger UTF-8 value must not)")
        XCTAssertFalse(try apply("Old", 1999))
        XCTAssertFalse(try apply("   ", 3000), "a blank nickname is not a removal")
        XCTAssertEqual(try title(id), "Mars")
        XCTAssertTrue(try apply("", 2001))
        XCTAssertEqual(try title(id), "Mara Okafor")
        XCTAssertEqual(try outbox(), [], "an applied change was queued (echoed)")
    }

    func testASyncedWinnerDiscardsOnlyItsPeersSupersededPublication() throws {
        let id = try maraChat()
        let database = try XCTUnwrap(database)
        let other = "11111111-2222-4333-8444-555555555555"
        try peers().setNickname(aci: other, nickname: ContactNickname("Other"), now: 1000)

        for (index, incoming) in ["Zed", ""].enumerated() {
            let localTime = Int64(2000 + index * 1000)
            try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: localTime)
            XCTAssertTrue(try outbox().contains("nickname:\(Self.peer)"))

            try database.queue.write { db in
                XCTAssertTrue(try PeerProfileStore.applySyncedNickname(
                    db, aci: Self.peer, nickname: incoming, timestamp: localTime + 1
                ))
            }

            XCTAssertEqual(try title(id), incoming.isEmpty ? "Mara Okafor" : incoming)
            XCTAssertEqual(try outbox(), ["nickname:\(other)"], "the remote winner would be echoed")
            let pending = try AccountStateStore(database: database).pendingPublications(now: localTime + 2)
            let nicknamePeers = pending.compactMap { publication -> String? in
                guard case let .nickname(_, aci, _, _) = publication else { return nil }
                return aci
            }
            XCTAssertEqual(nicknamePeers, [other], "a queued local write became a publication of remote state")
        }
    }

    func testAnIgnoredSyncedChangeKeepsTheLocalPublication() throws {
        let id = try maraChat()
        let database = try XCTUnwrap(database)
        try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: 2000)
        let outbox = AccountStateStore(database: database)
        let before = try outbox.pendingPublications(now: 2001)

        for timestamp in [Int64(1999), Int64(2000)] {
            try database.queue.write { db in
                XCTAssertFalse(try PeerProfileStore.applySyncedNickname(
                    db, aci: Self.peer, nickname: "Zed", timestamp: timestamp
                ))
            }
            XCTAssertEqual(try outbox.pendingPublications(now: 2002), before)
            XCTAssertEqual(try title(id), "Mars")
        }
    }

    func testNoExporterCarriesTheNickname() throws {
        let id = try maraChat()
        try peers().setNickname(conversationID: id, nickname: ContactNickname("Mars"), now: 1000)

        let exported = try read { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT c.title, \(ExportableTitle.peerColumns) FROM conversations c \(ExportableTitle.peerJoin)
                WHERE c.id = ?
                """,
                arguments: [id]
            ).map(ExportableTitle.resolve)
        }
        XCTAssertEqual(exported, "Mara Okafor", "the nickname left the device as the exported title")
        XCTAssertNil(ExportableTitle.resolve(
            title: "Mars", contactName: nil, profileName: nil, username: nil, nickname: "Mars"
        ), "a nickname-only title is exported as no title")
        XCTAssertEqual(
            ExportableTitle.resolve(title: "Mara", contactName: nil, profileName: "Mara", username: nil, nickname: nil),
            "Mara"
        )
    }

    func testANicknameForAPeerWithoutAChatIsKeptForWhenOneOpens() throws {
        try peers().setNickname(aci: Self.peer, nickname: ContactNickname("Mars"), now: 1000)

        let id = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)

        XCTAssertEqual(try title(id), "Mars")
    }

    func testANicknameForAGroupOrUnknownConversationIsRefused() throws {
        XCTAssertThrowsError(try peers().setNickname(
            conversationID: "no-such-chat", nickname: ContactNickname("Mars"), now: 1
        )) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertEqual(try outbox(), [])
    }
}
