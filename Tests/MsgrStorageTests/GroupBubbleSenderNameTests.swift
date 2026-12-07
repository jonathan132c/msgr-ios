import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.10-IOS: a group bubble's sender name is the name Group info shows for that member
/// (`GroupStore.memberName`): peer_profiles first in `DisplayNameRule` order (nickname, profile name, username, contact
/// name), then the direct title, then the roster name, "Unknown" only when nothing is known — read at snapshot time,
/// so a name learned after the message arrives renames the bubble on the next snapshot and in the live stream. Names
/// are written through the production writers; only the legacy fallbacks (a stale direct title, a roster name) are
/// fixture rows, because they pin that the old chain still works when peer_profiles knows nothing.
final class GroupBubbleSenderNameTests: XCTestCase {
    private static let groupID = "3c9e1f0a-7b2d-4e8f-a1c3-5d7e9f0b2a4c"
    private static let own = "00000000-0000-4000-8000-000000000000"
    private static let key = Data(repeating: 0x22, count: 32)

    private var directory: URL?
    private var database: MsgrDatabase?
    private var timestamp: Int64 = 100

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

    private static func aci(_ index: Int) -> String {
        "6a0b1c2d-3e4f-4a5b-8c6d-\(String(format: "%012d", index + 1))"
    }

    private func groups() throws -> GroupStore {
        try GroupStore(database: XCTUnwrap(database))
    }

    private func messages() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func peers() throws -> PeerProfileStore {
        try PeerProfileStore(database: XCTUnwrap(database))
    }

    /// A server-confirmed group whose roster is `members` (no roster display names unless given).
    private func saveGroup(_ members: [GroupMember]) throws -> String {
        try groups().save(GroupRecord(
            id: Self.groupID,
            key: Data(repeating: 0x01, count: 32),
            revision: 1,
            name: "Tenants",
            members: members
        ))
    }

    /// Applies one incoming group text from `sender` through the production envelope apply.
    private func receive(from sender: String, body: String) throws {
        timestamp += 1
        _ = try messages().apply(
            .groupText(groupID: Self.groupID, timestamp: timestamp, body: body, quote: nil, expireTimerSeconds: nil),
            guid: "guid-\(timestamp)",
            sourceAci: sender,
            sourceDeviceId: 1,
            receivedAt: timestamp
        )
    }

    private func senderName(of body: String, in conversationID: String) throws -> String? {
        let snapshot = try messages().snapshot(conversationID: conversationID)
        let message = try XCTUnwrap(snapshot.messages.first { $0.body == body }, "no bubble for \(body)")
        return message.senderName
    }

    private func memberName(_ aci: String) throws -> String? {
        try groups().memberName(groupID: Self.groupID, aci: aci)
    }

    /// Writes a legacy direct conversation whose stored title disagrees with the peer's current name.
    private func insertDirect(_ aci: String, title: String) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: "INSERT INTO conversations (id, kind, recipient_aci, title) VALUES (?, 'direct', ?, ?)",
                arguments: ["direct-\(aci)", aci, title]
            )
        }
    }

    // MARK: - AC1

    func testAContactNameOnlyMemberIsNamedLikeGroupInfo() throws {
        let dana = Self.aci(0)
        let conversationID = try saveGroup([GroupMember(aci: dana, role: .member)])
        try peers().rememberContactName(aci: dana, name: "Dana Reyes")

        try receive(from: dana, body: "hello")

        XCTAssertEqual(try memberName(dana), "Dana Reyes")
        XCTAssertEqual(try senderName(of: "hello", in: conversationID), try memberName(dana))
    }

    // MARK: - AC2

    func testANicknameOnlyMemberIsNamedLikeGroupInfo() throws {
        let mara = Self.aci(1)
        let conversationID = try saveGroup([GroupMember(aci: mara, role: .member)])
        try peers().setNickname(aci: mara, nickname: ContactNickname("Mars"), now: 1000)

        try receive(from: mara, body: "nick")

        XCTAssertEqual(try senderName(of: "nick", in: conversationID), "Mars")
        XCTAssertEqual(try senderName(of: "nick", in: conversationID), try memberName(mara))
    }

    func testAProfileNameOnlyMemberIsNamedLikeGroupInfo() throws {
        let omar = Self.aci(2)
        let conversationID = try saveGroup([GroupMember(aci: omar, role: .member)])
        let peerStore = try peers()
        try peerStore.learnProfileKey(aci: omar, key: Self.key)
        try peerStore.recordFetch(
            aci: omar,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Omar Haddad"), about: nil, avatar: nil),
            now: 1
        )

        try receive(from: omar, body: "profile")

        XCTAssertEqual(try senderName(of: "profile", in: conversationID), "Omar Haddad")
        XCTAssertEqual(try senderName(of: "profile", in: conversationID), try memberName(omar))
    }

    func testAUsernameOnlyMemberIsNamedLikeGroupInfo() throws {
        let lee = Self.aci(3)
        let conversationID = try saveGroup([GroupMember(aci: lee, role: .member)])
        try peers().rememberUsername(aci: lee, username: XCTUnwrap(Username("lee.42")))

        try receive(from: lee, body: "username")

        let expected = try XCTUnwrap(memberName(lee))
        XCTAssertEqual(try senderName(of: "username", in: conversationID), expected)
        XCTAssertNotEqual(expected, "Unknown")
    }

    func testANicknameWinsOverADirectTitleExactlyAsInGroupInfo() throws {
        let mara = Self.aci(4)
        let conversationID = try saveGroup([GroupMember(aci: mara, role: .member)])
        try peers().setNickname(aci: mara, nickname: ContactNickname("Mars"), now: 1000)
        try insertDirect(mara, title: "Mara Old Title")

        try receive(from: mara, body: "titled")

        let info = try groups().info(conversationID: conversationID, localAci: Self.own)
        XCTAssertEqual(info.members.map(\.name), ["Mars"])
        XCTAssertEqual(try senderName(of: "titled", in: conversationID), "Mars")
    }

    // MARK: - AC3

    func testEveryRosterMemberReadsTheSameNameInGroupInfoAndTheBubble() throws {
        let acis = (10 ..< 17).map(Self.aci)
        var members = acis.map { GroupMember(aci: $0, role: .member) }
        members[5].displayName = "Roster Rae"
        let conversationID = try saveGroup(members)
        let peerStore = try peers()
        try peerStore.setNickname(aci: acis[0], nickname: ContactNickname("Nick"), now: 1000)
        try peerStore.learnProfileKey(aci: acis[1], key: Self.key)
        try peerStore.recordFetch(
            aci: acis[1],
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Pat Profile"), about: nil, avatar: nil),
            now: 1
        )
        try peerStore.rememberUsername(aci: acis[2], username: XCTUnwrap(Username("uma.17")))
        try peerStore.rememberContactName(aci: acis[3], name: "Cam Contact")
        try insertDirect(acis[4], title: "Tia Title")
        // acis[5]: the roster display name only; acis[6]: nameless.
        for (index, aci) in acis.enumerated() {
            try receive(from: aci, body: "member \(index)")
        }

        let info = try groups().info(conversationID: conversationID, localAci: Self.own)
        XCTAssertEqual(info.members.count, acis.count)
        for (index, aci) in acis.enumerated() {
            let bubble = try senderName(of: "member \(index)", in: conversationID)
            XCTAssertEqual(bubble, info.members[index].name ?? "Unknown", "member \(index) differs from Group info")
            XCTAssertEqual(bubble, try memberName(aci) ?? "Unknown", "member \(index) differs from memberName")
            if index == 6 {
                XCTAssertNil(try memberName(aci))
                XCTAssertEqual(bubble, "Unknown")
            } else {
                XCTAssertNotEqual(bubble, "Unknown", "named member \(index) read Unknown")
            }
        }
    }

    // MARK: - AC4

    func testANameLearnedAfterTheMessageShowsOnTheNextSnapshot() throws {
        let dana = Self.aci(20)
        let conversationID = try saveGroup([GroupMember(aci: dana, role: .member)])
        try receive(from: dana, body: "early")
        XCTAssertEqual(try senderName(of: "early", in: conversationID), "Unknown")

        try peers().rememberContactName(aci: dana, name: "Dana Reyes")

        XCTAssertEqual(try senderName(of: "early", in: conversationID), "Dana Reyes")
    }

    func testTheLiveConversationRenamesTheBubbleWhenOnlyPeerProfilesChange() async throws {
        let dana = Self.aci(21)
        let conversationID = try saveGroup([GroupMember(aci: dana, role: .member)])
        try receive(from: dana, body: "live")
        let peerStore = try peers()
        let unnamed = expectation(description: "the Unknown bubble")
        let renamed = expectation(description: "the renamed bubble")
        let stream = try messages().conversation(conversationID)
        let consumer = Task {
            var sawUnnamed = false
            for try await snapshot in stream {
                let name = snapshot.messages.first { $0.body == "live" }?.senderName
                if !sawUnnamed, name == "Unknown" {
                    sawUnnamed = true
                    unnamed.fulfill()
                } else if name == "Dana Reyes" {
                    renamed.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [unnamed], timeout: 5)
        try peerStore.rememberContactName(aci: dana, name: "Dana Reyes")
        await fulfillment(of: [renamed], timeout: 5)
        consumer.cancel()
    }

    // MARK: - Regressions

    func testAMixedCaseSourceAciStillResolves() throws {
        let dana = Self.aci(30)
        let conversationID = try saveGroup([GroupMember(aci: dana, role: .member)])
        try peers().rememberContactName(aci: dana, name: "Dana Reyes")

        try receive(from: dana.uppercased(), body: "upper")

        XCTAssertEqual(try senderName(of: "upper", in: conversationID), "Dana Reyes")
    }

    func testTheLegacyFallbacksStillNameAMemberPeerProfilesDoesNotKnow() throws {
        let tia = Self.aci(31)
        let rae = Self.aci(32)
        let conversationID = try saveGroup([
            GroupMember(aci: tia, role: .member),
            GroupMember(aci: rae, role: .member, displayName: "Roster Rae"),
        ])
        try insertDirect(tia, title: "Tia Title")

        try receive(from: tia, body: "from tia")
        try receive(from: rae, body: "from rae")

        XCTAssertEqual(try senderName(of: "from tia", in: conversationID), "Tia Title")
        XCTAssertEqual(try senderName(of: "from rae", in: conversationID), "Roster Rae")
    }

    func testOnlyIncomingGroupTextsCarryASenderName() throws {
        let dana = Self.aci(33)
        let conversationID = try saveGroup([GroupMember(aci: dana, role: .member)])
        let messageStore = try messages()
        try peers().rememberContactName(aci: dana, name: "Dana Reyes")
        try messageStore.insertOutgoing(conversationID: conversationID, body: "mine", quote: nil, timestamp: 400)
        try groups().insertSystemRow(groupID: Self.groupID, text: "You changed the group name", timestamp: 500)
        _ = try messageStore.apply(
            .text(timestamp: 600, body: "direct", quote: nil),
            guid: "direct-1",
            sourceAci: dana,
            sourceDeviceId: 1,
            receivedAt: 600
        )

        let group = try messageStore.snapshot(conversationID: conversationID)
        XCTAssertEqual(group.messages.map(\.body), ["mine", "You changed the group name"])
        XCTAssertEqual(group.messages.map(\.senderName), [nil, nil], "an outgoing or system row carried a sender name")
        let directID = try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = ?",
                arguments: [dana]
            )
        }
        let direct = try messageStore.snapshot(conversationID: XCTUnwrap(directID))
        XCTAssertEqual(direct.messages.map(\.senderName), [nil], "a direct row carried a sender name")
    }
}
