import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS review: the group-key fan-out reaches every member even when one member's 1:1 send fails, records
/// who it missed, and re-delivers the key to them ahead of the next group send.
final class GroupKeyFanOutTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testOneUnreachableMemberDoesNotStopTheKeyReachingTheOthers() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let alice = group.alice.party
        // No bundle or PUT route is stubbed for this member: every send to them fails.
        let unreachable = UUID().uuidString.lowercased()
        let key = try XCTUnwrap(group.alice.groups.group(id: group.id)?.key)
        let toBob = alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count
        let toCarol = alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count

        do {
            try await alice.sender.sendGroupKey(
                groupID: group.id,
                key: key,
                revision: 1,
                to: [unreachable, group.bob.party.aci, group.carol.party.aci],
                groups: group.alice.groups
            )
            XCTFail("an undeliverable member did not surface as a failure")
        } catch {}

        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.bob.party.aci)).count, toBob + 1)
        XCTAssertEqual(alice.server.requests(alice.putMessages(to: group.carol.party.aci)).count, toCarol + 1)
        XCTAssertEqual(try group.alice.groups.pendingKeyRecipients(groupID: group.id), [unreachable])
    }

    /// The PATCH committed, the new member's key send failed: the failure is visible, the member stays owed the key,
    /// and the next group send delivers it (then the sender key) before the batch.
    func testAMemberTheKeyMissedGetsItBeforeTheNextSend() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let alice = group.alice.party
        let dave = try MessagingFixture.party("dave", in: XCTUnwrap(directory))
        alice.server.on(group.patchGroup, .json(200, #"{"revision":2}"#))

        do {
            try await group.manager.update(groupID: group.id, GroupChange(addMembers: [dave.aci]))
            XCTFail("the undelivered key was not reported")
        } catch {
            guard case .distributionFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.role(of: dave.aci), .member)
        XCTAssertEqual(try group.alice.groups.pendingKeyRecipients(groupID: group.id), [dave.aci])

        try await MessagingFixture.connect(alice, to: dave, upload: MessagingFixture.publish(dave))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await alice.sender.sendGroupText(conversationID: conversation, body: "welcome", groups: group.alice.groups)

        XCTAssertEqual(try group.alice.groups.pendingKeyRecipients(groupID: group.id), [])
        let routes = alice.server.requests.map(RouteStubURLProtocol.route(of:))
        let batch = try XCTUnwrap(routes.lastIndex(of: group.putGroupMessages))
        let toDave = routes.indices.filter { routes[$0] == alice.putMessages(to: dave.aci) }
        XCTAssertEqual(toDave.count, 2, "expected the owed groupKey + the senderKeyDistribution to Dave")
        XCTAssertTrue(toDave.allSatisfy { $0 < batch })
        let owed = try MessagingFixture.envelope(XCTUnwrap(alice.batches(to: dave.aci).first), from: alice)
        let key = try await dave.processor.process(owed)
        XCTAssertEqual(key, .applied(.groupKeyApplied(groupID: group.id)))
    }
}
