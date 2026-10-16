import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS review: any 1:1 sender can make this device store a group it does not know yet (its `groupKey`
/// creates a placeholder record with the sender's key, revision and roster). Joining that group through an invite link
/// must not inherit the stranger's state: the key, roster and revision are reset and the server's roster is fetched,
/// so the real admin's `groupKey` is the one that is applied.
final class GroupJoinPlaceholderTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAJoinDiscardsAStrangersPreSeededKeyRosterAndRevision() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let mallory = try MessagingFixture.party("mallory", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await Self.connect([mallory, bob], to: alice)
        let groups = GroupStore(database: alice.database)
        let manager = GroupManager(groups: groups, sender: alice.sender, client: alice.server.client)
        let groupID = UUID().uuidString.lowercased()

        // Mallory, a stranger to the group, pre-seeds it with her key at a huge revision.
        let forged = Data(repeating: 0x66, count: 32)
        try await mallory.sender.submit(
            .groupKey(groupId: groupID, key: forged, revision: 9999),
            timestamp: mallory.sender.nextTimestamp(),
            to: alice.aci
        )
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: mallory, to: alice))
        XCTAssertEqual(try groups.group(id: groupID)?.key, forged, "the pre-seed precondition did not hold")

        // Alice joins through Bob's invite link; the server's roster is Bob (admin) and Alice.
        let adminKey = Data(repeating: 0x2B, count: 32)
        let link = "abcdefabcdefabcdefabcdefabcdefab"
        alice.server.on(
            "POST /v1/groups/join/\(link)",
            .json(200, #"{"id":"\#(groupID)","role":"member","revision":3}"#)
        )
        try Self.serveRoster(groupID, admin: bob.aci, member: alice.aci, key: adminKey, on: alice)

        _ = try await manager.join(linkId: link)

        let joined = try XCTUnwrap(groups.group(id: groupID))
        XCTAssertNil(joined.key, "the join kept the stranger's key")
        XCTAssertEqual(joined.revision, 3, "the join kept the stranger's revision")
        XCTAssertNil(joined.role(of: mallory.aci), "the stranger is still on the roster")
        XCTAssertEqual(joined.role(of: bob.aci), .admin, "the server's roster was not fetched after the join")
        XCTAssertEqual(joined.role(of: alice.aci), .member)

        // The real admin's key now applies.
        try await bob.sender.submit(
            .groupKey(groupId: groupID, key: adminKey, revision: 4),
            timestamp: bob.sender.nextTimestamp(),
            to: alice.aci
        )
        let outcome = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))
        XCTAssertEqual(outcome, .applied(.groupKeyApplied(groupID: groupID)))
        XCTAssertEqual(try groups.group(id: groupID)?.key, adminKey, "the admin's key was refused")
        XCTAssertEqual(try groups.group(id: groupID)?.revision, 4)
    }

    /// Offline at join time: the placeholder is still reset (no key, the joined revision, only this account on the
    /// roster), so nothing the stranger chose survives.
    func testAnOfflineJoinStillResetsThePlaceholder() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let groups = GroupStore(database: alice.database)
        let manager = GroupManager(groups: groups, sender: alice.sender, client: alice.server.client)
        let groupID = UUID().uuidString.lowercased()
        let stranger = UUID().uuidString.lowercased()
        try groups.save(
            GroupRecord(
                id: groupID,
                key: Data(repeating: 0x66, count: 32),
                revision: 9999,
                name: nil,
                members: [GroupMember(aci: stranger, role: .member)]
            )
        )
        let link = "abcdefabcdefabcdefabcdefabcdefab"
        alice.server.on(
            "POST /v1/groups/join/\(link)",
            .json(200, #"{"id":"\#(groupID)","role":"member","revision":3}"#)
        )

        _ = try await manager.join(linkId: link)

        let joined = try XCTUnwrap(groups.group(id: groupID))
        XCTAssertNil(joined.key)
        XCTAssertEqual(joined.revision, 3)
        XCTAssertEqual(joined.members.map(\.aci), [alice.aci])
        XCTAssertFalse(joined.senderKeyDistributed)
    }

    /// Gives each sender a session to `recipient`, each on its own one-time prekey.
    private static func connect(_ senders: [MessagingParty], to recipient: MessagingParty) async throws {
        let upload = try await MessagingFixture.publish(recipient)
        for (index, sender) in senders.enumerated() {
            let device = try MessagingFixture.device(
                upload,
                deviceId: recipient.deviceId,
                registrationId: recipient.registrationId,
                oneTime: index
            )
            try sender.server.on(
                "GET /v1/keys/\(recipient.aci)/*",
                MessagingFixture.bundle(upload, [device])
            )
            sender.server.on(sender.putMessages(to: recipient.aci), ProtocolFixture.accepted)
        }
    }

    /// `GET /groups/{id}` on `party`'s server answers `admin` (admin) and `member` (member).
    private static func serveRoster(
        _ groupID: String,
        admin: String,
        member: String,
        key: Data,
        on party: MessagingParty
    ) throws {
        let served = try GroupResponse(
            id: groupID,
            revision: 3,
            members: [GroupMemberWire(aci: admin, role: "admin"), GroupMemberWire(aci: member, role: "member")],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: GroupStateCipher.seal(GroupState(name: "Tenants", description: ""), key: key),
            inviteLinkApproval: false
        )
        try party.server.on(
            "GET /v1/groups/\(groupID)",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
        )
    }
}
