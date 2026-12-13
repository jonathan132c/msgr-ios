import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: a peer's fetched screenshot flag is stored with the fetch (under the same key guard as the rest of
/// it), cleared by a completed answer that carries no profile, kept by a transient failure, and reaches the chat list,
/// the conversation snapshot and the group roster through the production readers — never for a group or note to self.
/// Both live observations re-emit when a fetch changes it.
final class PeerProfileScreenshotFlagTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)
    private static let otherKey = Data(repeating: 0x22, count: 32)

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
    private func record(allowed: Bool, key: Data = key, aci: String = peer) throws -> Bool {
        try peers().recordFetch(
            aci: aci,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil, screenshotsAllowed: allowed),
            now: 1
        )
    }

    private func flag(of id: String) throws -> Bool? {
        try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.allowsScreenshots
    }

    // MARK: - Store

    func testTheFlagIsStoredWithTheFetchAndOnlyUnderItsKey() throws {
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false, "a never-fetched peer has no flag")

        XCTAssertTrue(try record(allowed: true))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true)

        // A fetch made with a key the peer has since replaced records nothing: the flag stays what it was.
        XCTAssertFalse(try record(allowed: false, key: Self.otherKey))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true)

        XCTAssertTrue(try record(allowed: false))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false, "a fetched false replaces a true")
    }

    func testAFetchWithNoProfileClearsTheFlagAndATransientFailureKeepsIt() throws {
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try record(allowed: true)

        try peers.recordFetchFailure(aci: Self.peer, retryAt: 100)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true, "a transient failure cleared it")

        // 404 / an answer the key does not open: nothing is left to open a true from.
        XCTAssertFalse(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.otherKey, now: 2), "wrong key")
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true)
        XCTAssertTrue(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.key, now: 3))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false)
    }

    // MARK: - Display surfaces

    func testTheChatRowAndTheHeaderCarryThePeersFlag() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertEqual(try flag(of: id), false)
        XCTAssertFalse(try messages().snapshot(conversationID: id).peerAllowsScreenshots)

        try record(allowed: true)
        XCTAssertEqual(try flag(of: id), true)
        XCTAssertTrue(try messages().snapshot(conversationID: id).peerAllowsScreenshots)

        try record(allowed: false)
        XCTAssertEqual(try flag(of: id), false)
        XCTAssertFalse(try messages().snapshot(conversationID: id).peerAllowsScreenshots)
    }

    /// A group and note to self never carry a peer's flag, even with a flagged peer_profiles row in the same database.
    func testAGroupAndNoteToSelfNeverCarryTheFlag() throws {
        let conversations = try conversations()
        try conversations.insertConversation(NewConversation(id: "g1", kind: .group, title: "Tenants"))
        try conversations.insertConversation(NewConversation(id: "n1", kind: .noteToSelf, title: "Note to Self"))
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        try record(allowed: true)

        let entries = try conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.filter(\.allowsScreenshots).map(\.id), [])
        XCTAssertFalse(try messages().snapshot(conversationID: "g1").peerAllowsScreenshots)
        XCTAssertFalse(try messages().snapshot(conversationID: "n1").peerAllowsScreenshots)
    }

    func testAMessageRequestRowCarriesTheFlagToo() throws {
        let conversations = try conversations()
        try conversations.insertConversation(NewConversation(
            id: "r1",
            kind: .direct,
            title: "Mara",
            recipientAci: Self.peer,
            isMessageRequest: true
        ))
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        try record(allowed: true)

        let requests = try conversations.pendingRequests()
        XCTAssertEqual(requests.first { $0.id == "r1" }?.allowsScreenshots, true)
    }

    /// Group info's roster reads the flag in its one roster query: a flagged member carries it, an unflagged one and a
    /// member with no profile row do not, and this account's own row never does (its setting is local).
    func testTheGroupRosterCarriesEachMembersFlagButNeverTheOwnRow() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        let own = "00000000-0000-4000-8000-000000000000"
        let plain = "00000000-0000-4000-8000-000000000002"
        let unknown = "00000000-0000-4000-8000-000000000003"
        for aci in [own, Self.peer, plain] {
            try peers().learnProfileKey(aci: aci, key: Self.key)
        }
        try record(allowed: true, aci: Self.peer)
        try record(allowed: false, aci: plain)
        try record(allowed: true, aci: own)
        let members = [own, Self.peer, plain, unknown].map {
            GroupMember(aci: $0, role: .member, displayName: "Member \($0.suffix(2))")
        }
        let conversationID = try groups.save(GroupRecord(
            id: "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00",
            key: nil,
            revision: 1,
            name: "Tenants",
            members: members
        ))

        let info = try groups.info(conversationID: conversationID, localAci: own)

        XCTAssertEqual(info.members.map(\.isSelf), [true, false, false, false], "this account first")
        XCTAssertEqual(info.members.map(\.allowsScreenshots), [false, true, false, false])
    }

    /// The Calls list reads the flag of the call's direct peer through the conversation join, and re-emits with it.
    func testACallHistoryRowCarriesThePeersFlag() throws {
        _ = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let call = CallHistoryRecord(
            callId: "call-1",
            peerAci: Self.peer,
            direction: .incoming,
            video: false,
            startedAt: 1000,
            connectedAt: 1100,
            endedAt: 1200,
            outcome: .completed
        )
        XCTAssertEqual(try messages().recordCall(call), .recorded)
        XCTAssertEqual(try messages().callHistory().map(\.peerAllowsScreenshots), [false])

        try record(allowed: true)
        XCTAssertEqual(try messages().callHistory().map(\.peerAllowsScreenshots), [true])
    }

    // MARK: - Live observations

    /// The chat list's `ValueObservation` reads `peer_profiles` (the row's flag subquery), so a fetch recorded by
    /// another writer re-emits the row with the flag — first true, then back to false. Red without the SQL fragment:
    /// no snapshot ever carries it.
    func testTheLiveChatListRepublishesTheRowWhenTheFlagChanges() async throws {
        let conversations = try conversations()
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the row without a flag")
        let flagged = expectation(description: "the flagged row")
        let cleared = expectation(description: "the row after the flag was cleared")
        let stream = conversations.chatList(ChatListQuery())
        let consumer = Task {
            var sawInitial = false
            var sawFlagged = false
            for try await snapshot in stream {
                let allows = snapshot.entries.first { $0.id == id }?.allowsScreenshots
                if !sawInitial, allows == false {
                    sawInitial = true
                    initial.fulfill()
                } else if !sawFlagged, allows == true {
                    sawFlagged = true
                    flagged.fulfill()
                } else if sawFlagged, allows == false {
                    cleared.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try record(allowed: true)
        await fulfillment(of: [flagged], timeout: 5)
        try record(allowed: false)
        await fulfillment(of: [cleared], timeout: 5)
        consumer.cancel()
    }

    /// Group info's live roster (`GroupStore.infoUpdates`) reads the same `peer_profiles` join as `info`, so a fetch
    /// recorded by another writer re-emits the member row with the flag while the screen stays open.
    func testTheLiveGroupInfoRepublishesTheRosterWhenAMembersFlagChanges() async throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        let own = "00000000-0000-4000-8000-000000000000"
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let conversationID = try groups.save(GroupRecord(
            id: "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00",
            key: nil,
            revision: 1,
            name: "Tenants",
            members: [own, Self.peer].map { GroupMember(aci: $0, role: .member) }
        ))
        let initial = expectation(description: "the roster without a flag")
        let flagged = expectation(description: "the roster with the member's flag")
        let stream = groups.infoUpdates(conversationID: conversationID, localAci: own)
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                let flags = snapshot.members.map(\.allowsScreenshots)
                if !sawInitial, flags == [false, false] {
                    sawInitial = true
                    initial.fulfill()
                } else if flags == [false, true] {
                    flagged.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try record(allowed: true)
        await fulfillment(of: [flagged], timeout: 5)
        consumer.cancel()
    }

    func testTheLiveConversationRepublishesTheHeaderWhenTheFlagChanges() async throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the header without a flag")
        let flagged = expectation(description: "the header with the flag")
        let store = try messages()
        let stream = store.conversation(id)
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, !snapshot.peerAllowsScreenshots {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.peerAllowsScreenshots {
                    flagged.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try record(allowed: true)
        await fulfillment(of: [flagged], timeout: 5)
        consumer.cancel()
    }
}

extension PeerProfileScreenshotFlagTests {
    /// A fetch that brings the flag already stored never names the column in an UPDATE: GRDB wakes every observation
    /// that reads `screenshots_allowed` (Group info's roster, the Stories query, the chat list) on any UPDATE that SETs
    /// it, whatever the value. A TEMP `AFTER UPDATE OF` trigger fires exactly on such a statement, so it counts the
    /// writes an observation would see. Red while recordFetch / recordFetchWithoutProfile set the column every time.
    func testAnUnchangedFlagIsNeverRewritten() throws {
        let queue = try XCTUnwrap(database).queue
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try record(allowed: false)
        try queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TABLE flag_writes (n INTEGER NOT NULL);
            CREATE TEMP TRIGGER count_flag_writes AFTER UPDATE OF screenshots_allowed ON peer_profiles
            BEGIN INSERT INTO flag_writes (n) VALUES (1); END;
            """)
        }
        func writes() throws -> Int {
            try queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM temp.flag_writes") ?? 0 }
        }

        try record(allowed: false)
        try record(allowed: false)
        XCTAssertEqual(try writes(), 0, "a fetch with the same flag rewrote it")
        try record(allowed: true)
        XCTAssertEqual(try writes(), 1, "a changed flag is written")
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true)
        try record(allowed: true)
        XCTAssertEqual(try writes(), 1)

        XCTAssertTrue(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.key, now: 4))
        XCTAssertEqual(try writes(), 2, "a completed fetch with no profile clears a true")
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false)
        XCTAssertTrue(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.key, now: 5))
        XCTAssertEqual(try writes(), 2, "an already-clear flag was rewritten")
    }
}
