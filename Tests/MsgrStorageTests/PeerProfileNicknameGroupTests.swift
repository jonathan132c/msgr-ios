import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-18.5-IOS: group member rows read the shared resolver, so a private nickname names a member first — even
/// over the roster's display name and with no direct chat — and the row falls back once the nickname is removed.
final class PeerProfileNicknameGroupTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)
    private static let groupID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
    private static let own = "00000000-0000-4000-8000-000000000000"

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

    private func saveGroup(_ groups: GroupStore) throws -> String {
        try groups.save(GroupRecord(
            id: Self.groupID,
            key: Data(repeating: 0x01, count: 32),
            revision: 1,
            name: "Tenants",
            members: [GroupMember(aci: Self.peer, role: .member, displayName: "Roster Mara")]
        ))
    }

    func testGroupMemberRowsReadTheNicknameFirst() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        let peers = PeerProfileStore(database: database)
        let conversationID = try saveGroup(groups)
        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Roster Mara")

        try peers.setNickname(aci: Self.peer, nickname: ContactNickname("Mars"), now: 1000)

        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Mars")
        let info = try groups.info(conversationID: conversationID, localAci: Self.own)
        XCTAssertEqual(info.members.map(\.name), ["Mars"])

        try peers.setNickname(aci: Self.peer, nickname: nil, now: 2000)
        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Roster Mara")
    }

    func testGroupMembersUseTheSharedResolverWithoutADirectConversation() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        let id = try saveGroup(groups)
        let peerStore = PeerProfileStore(database: database)
        try peerStore.learnProfileKey(aci: Self.peer, key: Self.key)
        try peerStore.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        )

        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Mara Okafor")
        try peerStore.setNickname(aci: Self.peer, nickname: ContactNickname("Mars"), now: 1000)
        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Mars")
        try peerStore.setNickname(aci: Self.peer, nickname: nil, now: 2000)
        XCTAssertEqual(try groups.memberName(groupID: Self.groupID, aci: Self.peer), "Mara Okafor")
        let info = try groups.info(conversationID: id, localAci: Self.own)
        XCTAssertEqual(info.members.map(\.name), ["Mara Okafor"])
    }
}
