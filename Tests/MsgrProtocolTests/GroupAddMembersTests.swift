import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.5-IOS AC6: adding people from Add members is ONE `PATCH /groups/{id}` (the expected revision, every selected
/// aci as `member`, exactly one retry after a 409), the group key goes to each new member's device inside a 1:1
/// `groupKey` document their own `EnvelopeProcessor` applies, and the group shows ONE "You added Mara and Jonas" row.
/// A 403 is the distinct `.forbidden` and changes nothing. Alice's stub server records every request, so the counts are
/// what left the device.
final class GroupAddMembersTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAddingTwoPeopleIsOnePatchKeysEachDeviceAndWritesOneRow() async throws {
        let setup = try await AddMembersScenario.make(in: XCTUnwrap(directory))
        let group = setup.group
        let alice = group.alice.party
        alice.server.on(group.patchGroup, .json(200, #"{"revision":2}"#))

        try await group.manager.update(
            groupID: group.id,
            GroupChange(addMembers: [setup.mara.aci, setup.jonas.aci])
        )

        let patches = alice.server.requests(group.patchGroup)
        XCTAssertEqual(patches.count, 1, "the add was not exactly one PATCH")
        let patch = try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: XCTUnwrap(patches.first?.httpBody))
        XCTAssertEqual(patch.revision, 1, "the PATCH did not carry the expected revision")
        let roster = try XCTUnwrap(patch.members)
        for aci in [setup.mara.aci, setup.jonas.aci] {
            XCTAssertEqual(roster.first { $0.aci == aci }?.role, "member", "\(aci) was not added as member")
        }
        XCTAssertNil(patch.stateCiphertext, "an add re-sealed the state")

        let key = try XCTUnwrap(group.alice.groups.group(id: group.id)?.key)
        for member in [setup.mara, setup.jonas] {
            let batches = try alice.batches(to: member.aci)
            XCTAssertEqual(batches.count, 1, "expected one groupKey envelope")
            let outcome = try await member.processor.process(
                MessagingFixture.envelope(XCTUnwrap(batches.first), from: alice)
            )
            XCTAssertEqual(outcome, .applied(.groupKeyApplied(groupID: group.id)))
            XCTAssertEqual(try GroupStore(database: member.database).group(id: group.id)?.key, key)
        }

        let rows = try setup.systemRows()
        XCTAssertEqual(rows.filter { $0.hasPrefix("You added") }, ["You added Mara and Jonas"])
    }

    func testA409EarnsExactlyOneRetryWithTheNamedRevision() async throws {
        let setup = try await AddMembersScenario.make(in: XCTUnwrap(directory))
        let group = setup.group
        let alice = group.alice.party
        alice.server.on(group.patchGroup, .json(409, #"{"revision":5}"#), .json(200, #"{"revision":6}"#))

        try await group.manager.update(groupID: group.id, GroupChange(addMembers: [setup.mara.aci]))

        let patches = try alice.server.requests(group.patchGroup).map {
            try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: XCTUnwrap($0.httpBody))
        }
        XCTAssertEqual(patches.map(\.revision), [1, 5], "a 409 did not earn exactly one retry")
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.revision, 6)
        XCTAssertEqual(try alice.batches(to: setup.mara.aci).count, 1, "the key was sent more than once")
        XCTAssertEqual(try setup.systemRows().filter { $0.hasPrefix("You added") }, ["You added Mara"])
    }

    func testA403IsForbiddenAndChangesNothing() async throws {
        let setup = try await AddMembersScenario.make(in: XCTUnwrap(directory))
        let group = setup.group
        let alice = group.alice.party
        alice.server.on(group.patchGroup, .json(403, #"{"error":"FORBIDDEN"}"#))
        let before = try XCTUnwrap(group.alice.groups.group(id: group.id))

        do {
            try await group.manager.update(groupID: group.id, GroupChange(addMembers: [setup.mara.aci]))
            XCTFail("a 403 was not reported")
        } catch {
            XCTAssertEqual(error, .forbidden)
        }

        XCTAssertEqual(alice.server.requests(group.patchGroup).count, 1, "a 403 was retried")
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.members, before.members)
        XCTAssertEqual(try alice.batches(to: setup.mara.aci).count, 0, "a refused add sent the key")
        XCTAssertEqual(try setup.systemRows().filter { $0.hasPrefix("You added") }, [])
    }

    func testTheAddedRowJoinsFirstNamesLikeTheDesign() {
        XCTAssertEqual(GroupPresenterText.added(names: ["Mara Okafor"]), "You added Mara")
        XCTAssertEqual(GroupPresenterText.added(names: ["Mara Okafor", "Jonas Reyes"]), "You added Mara and Jonas")
        XCTAssertEqual(
            GroupPresenterText.added(names: ["Mara Okafor", "Jonas Reyes", "Dad"]),
            "You added Mara, Jonas and Dad"
        )
        XCTAssertEqual(GroupPresenterText.added(names: [nil, "  "]), "You added Unknown and Unknown")
    }
}

/// `GroupScenario` (Alice's group with Bob and Carol) plus Mara and Jonas: registered devices Alice has 1:1 chats with
/// (titled "Mara Okafor" / "Jonas Reyes", the names the system row reads), their bundles served by Alice's stub.
struct AddMembersScenario {
    let group: GroupScenario
    let mara: MessagingParty
    let jonas: MessagingParty

    static func make(in root: URL) async throws -> AddMembersScenario {
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let mara = try MessagingFixture.party("mara", in: root)
        let jonas = try MessagingFixture.party("jonas", in: root)
        for (party, title) in [(mara, "Mara Okafor"), (jonas, "Jonas Reyes")] {
            try await MessagingFixture.connect(alice, to: party, upload: MessagingFixture.publish(party))
            try alice.conversations.insertConversation(
                NewConversation(id: "direct-\(party.aci)", kind: .direct, title: title, recipientAci: party.aci)
            )
        }
        return AddMembersScenario(group: group, mara: mara, jonas: jonas)
    }

    /// The bodies of Alice's group conversation's system rows, oldest first.
    func systemRows() throws -> [String] {
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        return try group.alice.party.messages.snapshot(conversationID: conversation).messages
            .filter { $0.kind == .system }
            .compactMap(\.body)
    }
}
