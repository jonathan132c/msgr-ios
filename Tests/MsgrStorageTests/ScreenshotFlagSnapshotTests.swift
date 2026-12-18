import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: a peer's published "allows screenshots" flag, stored with its profile fetch and read back through the
/// production snapshot queries — the chat list (`ChatListEntry.peerScreenshotsAllowed`), the conversation header
/// (`ConversationSnapshot.peerScreenshotsAllowed`) and Group info's roster. A group and Note to Self read false, a
/// later
/// fetch can clear it, and both live observations re-emit when a fetch changes it (no reopen).
final class ScreenshotFlagSnapshotTests: XCTestCase {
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
    private func record(allowed: Bool, aci: String = peer, key: Data = key) throws -> Bool {
        try peers().recordFetch(
            aci: aci,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil, screenshotsAllowed: allowed),
            now: 1
        )
    }

    func testTheStoreKeepsTheFlagPerFetchAndResetsItWithoutAProfile() throws {
        let peers = try peers()
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false, "never fetched")

        try record(allowed: true)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true)
        try record(allowed: false)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false, "a later fetch clears it")

        try record(allowed: true)
        XCTAssertTrue(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.key, now: 2))
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, false, "a 404 / undecryptable resets it")

        try record(allowed: true)
        XCTAssertEqual(try peers.recordFetchFailure(aci: Self.peer, retryAt: 9), 1)
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.screenshotsAllowed, true, "a transient failure: no write")
    }

    func testAFetchMadeWithAReplacedKeyNeverWritesTheFlag() throws {
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertFalse(try record(allowed: true, key: Data(repeating: 0x22, count: 32)))
        XCTAssertEqual(try peers().profile(aci: Self.peer)?.screenshotsAllowed, false)
    }

    func testTheChatRowAndTheHeaderFollowTheStoredFlag() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        func row() throws -> Bool? {
            try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.peerScreenshotsAllowed
        }
        XCTAssertEqual(try row(), false)
        XCTAssertFalse(try messages().snapshot(conversationID: id).peerScreenshotsAllowed)

        try record(allowed: true)
        XCTAssertEqual(try row(), true)
        XCTAssertTrue(try messages().snapshot(conversationID: id).peerScreenshotsAllowed)

        try record(allowed: false)
        XCTAssertEqual(try row(), false)
        XCTAssertFalse(try messages().snapshot(conversationID: id).peerScreenshotsAllowed)
    }

    func testAGroupAndNoteToSelfReadFalseEvenWithAFlaggedPeer() throws {
        let conversations = try conversations()
        try conversations.insertConversation(NewConversation(id: "g1", kind: .group, title: "Tenants"))
        try conversations.insertConversation(NewConversation(id: "n1", kind: .noteToSelf, title: "Note to Self"))
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        try record(allowed: true)

        let entries = try conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.filter(\.peerScreenshotsAllowed).map(\.id), [])
        XCTAssertFalse(try messages().snapshot(conversationID: "g1").peerScreenshotsAllowed)
        XCTAssertFalse(try messages().snapshot(conversationID: "n1").peerScreenshotsAllowed)
    }

    func testGroupInfoRosterCarriesTheMembersFlagButNotThisAccounts() throws {
        let database = try XCTUnwrap(database)
        let own = "00000000-0000-4000-8000-000000000001"
        let other = "1c9d2e3f-4a5b-4c6d-8e7f-0a1b2c3d4e5f"
        let groups = GroupStore(database: database)
        _ = try groups.save(
            GroupRecord(
                id: "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00",
                key: nil,
                revision: 1,
                name: "Tenants",
                description: "",
                timerSeconds: 0,
                permissions: GroupPermissions(
                    addMembers: .members, sendMessages: .members, editInfo: .admins, pinMessages: .admins
                ),
                inviteLinkApproval: false,
                members: [
                    GroupMember(aci: own, role: .admin),
                    GroupMember(aci: other, role: .member, displayName: "Ines"),
                    GroupMember(aci: Self.peer, role: .member, displayName: "Mara"),
                ],
                senderKeyDistributed: true
            ),
            conversationID: "grp"
        )
        try peers().learnProfileKey(aci: other, key: Self.key)
        try record(allowed: true, aci: other)
        try peers().learnProfileKey(aci: own, key: Self.key)
        try record(allowed: true, aci: own)

        let members = try groups.info(conversationID: "grp", localAci: own).members
        XCTAssertEqual(members.map(\.isSelf), [true, false, false])
        XCTAssertEqual(members.map(\.screenshotsAllowed), [false, true, false])
    }

    func testTheLiveChatListRepublishesTheRowWhenTheFlagChanges() async throws {
        let conversations = try conversations()
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the row without the flag")
        let flagged = expectation(description: "the flagged row")
        let cleared = expectation(description: "the cleared row")
        let stream = conversations.chatList(ChatListQuery())
        let consumer = Task {
            var phase = 0
            for try await snapshot in stream {
                guard let allowed = snapshot.entries.first(where: { $0.id == id })?.peerScreenshotsAllowed else {
                    continue
                }
                if phase == 0, !allowed {
                    phase = 1
                    initial.fulfill()
                } else if phase == 1, allowed {
                    phase = 2
                    flagged.fulfill()
                } else if phase == 2, !allowed {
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

    func testTheLiveConversationRepublishesTheHeaderWhenTheFlagChanges() async throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer)
        try peers().learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the header without the flag")
        let flagged = expectation(description: "the flagged header")
        let stream = try messages().conversation(id)
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, !snapshot.peerScreenshotsAllowed {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.peerScreenshotsAllowed {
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
