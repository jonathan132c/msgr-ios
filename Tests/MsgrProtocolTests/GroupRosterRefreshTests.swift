import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS review: only the device that removes a member updates its own roster. Every other member learns the
/// rotated key (`groupKey`) while its stored roster still lists the removed member, so a group send must take the
/// roster from the server first — otherwise this device's fresh SenderKeyDistributionMessage, the post-rotation chain,
/// goes 1:1 to the removed member.
final class GroupRosterRefreshTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Bob (now admin) removed Carol server-side and rotated the key; Alice applied the rotated key, her stored roster
    /// still lists Carol. Her next send reaches Bob only.
    func testARotatedKeySendsNoSenderKeyToAMemberRemovedServerSide() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let alice = group.alice.party
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await alice.sender.sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)
        let rotated = Data(repeating: 0x5A, count: 32)
        // What applyGroupKey does with Bob's rotated key: the roster is untouched.
        try group.alice.groups.rotateKey(groupID: group.id, key: rotated, revision: 2)
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.role(of: group.carol.party.aci), .member)
        try serveRoster(group, revision: 2, key: rotated)
        let toCarol = alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count
        let toBob = alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count

        try await send(group, conversation, "after")

        XCTAssertEqual(
            alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count,
            toCarol,
            "the removed member received this device's post-rotation sender key"
        )
        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count, toBob + 1)
        XCTAssertEqual(try group.lastBatch().messages.map(\.destinationAci), [group.bob.party.aci])
        XCTAssertNil(try group.alice.groups.group(id: group.id)?.role(of: group.carol.party.aci))
    }

    /// Offline after a rotation: the roster cannot be confirmed, so the post-rotation sender key goes to nobody and
    /// the send fails (the row stays pending) rather than reach a possibly removed member.
    func testARotatedGroupWhoseRosterCannotBeFetchedDistributesNothing() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let alice = group.alice.party
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await alice.sender.sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)
        try group.alice.groups.rotateKey(groupID: group.id, key: Data(repeating: 0x5A, count: 32), revision: 2)
        let toCarol = alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count
        let toBob = alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count
        let batches = alice.server.requests(group.putGroupMessages).count

        do {
            try await send(group, conversation, "after")
            XCTFail("a rotated group was sent to without a confirmed roster")
        } catch {}

        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count, toCarol)
        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count, toBob)
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, batches)
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.senderKeyDistributed, false)
        let rows = try alice.messages.snapshot(conversationID: conversation).messages
        XCTAssertTrue(
            rows.contains { $0.body == "after" },
            "the failed send lost the text instead of keeping it pending"
        )
    }

    /// The send path the shell uses for a group conversation.
    private func send(_ group: GroupScenario, _ conversation: String, _ body: String) async throws {
        try await group.manager.sendText(conversationID: conversation, body: body)
    }

    /// `GET /groups/{id}` answers Bob (admin) and Alice: Carol was removed.
    private func serveRoster(_ group: GroupScenario, revision: Int, key: Data) throws {
        let served = try GroupResponse(
            id: group.id,
            revision: revision,
            members: [
                GroupMemberWire(aci: group.bob.party.aci, role: "admin"),
                GroupMemberWire(aci: group.alice.party.aci, role: "member"),
            ],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: GroupStateCipher.seal(GroupState(name: GroupScenario.name, description: ""), key: key),
            inviteLinkApproval: false
        )
        try group.alice.party.server.on(
            "GET /v1/groups/\(group.id)",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
        )
    }
}
