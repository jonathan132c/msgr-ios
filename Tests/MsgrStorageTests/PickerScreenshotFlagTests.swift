import Foundation
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the pickers (Add members, Find contacts) and the Stories list read the same stored
/// `peer_profiles.screenshots_allowed` as every other surface — a flagged person carries it, an unflagged one and one
/// with no profile row do not, and a group story row never does.
final class PickerScreenshotFlagTests: XCTestCase {
    private static let flagged = "00000000-0000-4000-8000-000000000011"
    private static let plain = "00000000-0000-4000-8000-000000000012"
    private static let unknown = "00000000-0000-4000-8000-000000000013"
    private static let key = Data(repeating: 0x11, count: 32)
    private static let now: Int64 = 1_767_312_000_000

    func testTheBatchedReadReturnsOnlyFlaggedPeers() throws {
        try withDatabase { database in
            let peers = PeerProfileStore(database: database)
            try seed(peers)
            XCTAssertEqual(
                try peers.screenshotsAllowedAcis([Self.flagged.uppercased(), Self.plain, Self.unknown, Self.flagged]),
                [Self.flagged]
            )
            XCTAssertEqual(try peers.screenshotsAllowedAcis([]), [])
        }
    }

    func testADirectStoryRowCarriesItsAuthorsFlagAndFollowsAChange() throws {
        try withDatabase { database in
            let peers = PeerProfileStore(database: database)
            try seed(peers)
            let conversations = ConversationStore(database: database)
            for aci in [Self.flagged, Self.plain] {
                _ = try conversations.openOrCreateDirectConversation(aci: aci)
            }
            let store = StoryStore(database: database, now: { Self.now })
            XCTAssertNil(try store.receive(story(Self.now), authorAci: Self.flagged, guid: "a", receivedAt: Self.now))
            XCTAssertNil(try store.receive(story(Self.now - 1), authorAci: Self.plain, guid: "b", receivedAt: Self.now))

            XCTAssertEqual(try store.snapshot().map(\.allowsScreenshots), [true, false])

            try record(peers, aci: Self.flagged, allowed: false)
            XCTAssertEqual(try store.snapshot().map(\.allowsScreenshots), [false, false])
        }
    }

    func testAGroupStoryRowNeverCarriesAMembersFlag() throws {
        try withDatabase { database in
            let peers = PeerProfileStore(database: database)
            try seed(peers)
            let group = "00000000-0000-4000-8000-000000000021"
            _ = try GroupStore(database: database).save(GroupRecord(
                id: group, key: nil, revision: 1, name: "Tenants",
                members: [GroupMember(aci: Self.flagged, role: .member)]
            ), conversationID: "tenants")
            let store = StoryStore(database: database, now: { Self.now })
            let content = NewStory(timestamp: Self.now, groupId: group, body: "x", background: "#3E6B14", font: "body")
            XCTAssertNil(try store.receive(content, authorAci: Self.flagged, guid: "g", receivedAt: Self.now))

            let rows = try store.snapshot()
            XCTAssertEqual(rows.map(\.isGroup), [true])
            XCTAssertEqual(rows.map(\.allowsScreenshots), [false])
        }
    }

    // MARK: - Helpers

    private func seed(_ peers: PeerProfileStore) throws {
        for aci in [Self.flagged, Self.plain] {
            try peers.learnProfileKey(aci: aci, key: Self.key)
        }
        try record(peers, aci: Self.flagged, allowed: true)
        try record(peers, aci: Self.plain, allowed: false)
    }

    private func record(_ peers: PeerProfileStore, aci: String, allowed: Bool) throws {
        XCTAssertTrue(try peers.recordFetch(
            aci: aci,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil, screenshotsAllowed: allowed),
            now: 1
        ))
    }

    private func story(_ timestamp: Int64) -> NewStory {
        NewStory(timestamp: timestamp, body: "hello", background: "#3E6B14", font: "display")
    }

    private func withDatabase(_ body: (MsgrDatabase) throws -> Void) throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        defer { try? database.close() }
        try body(database)
    }
}
