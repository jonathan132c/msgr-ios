import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// A first group text reaches a member who was offline as one drained page: the group key, the sender-key
/// distribution and the text, served in the relay's order. The sender takes the text's timestamp BEFORE it sends the
/// distribution, so the text carries the earliest client timestamp of the three; a drain that re-sorted by it
/// processed the text first, recorded it Undecryptable, acked it, and the group never appeared on the member's phone.
final class GroupDrainOrderTests: XCTestCase {
    private var directory: URL?
    private var coordinators: [DeliveryCoordinator] = []

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        for coordinator in coordinators {
            await coordinator.disconnect()
        }
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testADrainedFirstGroupTextIsStoredInTheGroupNotUndecryptable() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups
        )

        for member in [group.bob, group.carol] {
            let bob = member.party
            // The relay stored these in this order (1:1 key + distribution, then the batch) and serves them so.
            let served = try group.oneToOneEnvelopes(to: member) + [group.groupEnvelope(group.lastBatch(), to: member)]
            XCTAssertLessThan(
                try XCTUnwrap(served.last).timestamp,
                try XCTUnwrap(served.dropLast().last).timestamp,
                "precondition: the text's client timestamp precedes its sender-key distribution's"
            )
            try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(served, more: false))
            for envelope in served {
                bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
            }
            bob.server.on(bob.putMessages(to: group.alice.party.aci), ProtocolFixture.accepted)
            let coordinator = try DeliveryFixture.coordinator(bob)
            coordinators.append(coordinator)

            let result = try await coordinator.drain()

            XCTAssertEqual(
                DeliveryFixture.deletedGuids(bob),
                served.map(\.guid),
                "\(member.name): acked in served order"
            )
            let messageID = try XCTUnwrap(result.newTexts.first, "\(member.name): no group text was stored")
            XCTAssertEqual(result.newTexts.count, 1, member.name)
            XCTAssertEqual(
                try MessagingFixture.column(bob.database, "body", messageID: messageID) as String?,
                "hello",
                "\(member.name): the group text was drained before its sender key"
            )
            XCTAssertEqual(
                try MessagingFixture.column(bob.database, "conversation_id", messageID: messageID) as String?,
                try member.groups.conversationID(groupID: group.id),
                "\(member.name): the text did not land in the group conversation"
            )
        }
    }
}
