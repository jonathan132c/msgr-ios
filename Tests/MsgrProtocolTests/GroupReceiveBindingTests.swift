import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS review: the relay tags a group fan-out with a `groupId`, but that tag is untrusted. A sender-key
/// message carries its own distribution id (the group id it was encrypted for); the processor must refuse a fan-out
/// whose tag names a different group, so a relay cannot re-tag group A's ciphertext into group B's transcript.
final class GroupReceiveBindingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAFanOutReTaggedToAnotherGroupIsNeverStoredThere() async throws {
        let group = try await GroupScenario.make(in: XCTUnwrap(directory))
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation,
            body: "hello",
            groups: group.alice.groups
        )
        for envelope in try group.oneToOneEnvelopes(to: group.bob) {
            _ = try await group.bob.party.processor.process(envelope)
        }
        // Bob also belongs to group B, where Alice is an admin: only the distribution-id binding can refuse this.
        let other = UUID().uuidString.lowercased()
        let otherConversation = try group.bob.groups.save(
            GroupRecord(
                id: other,
                key: Data(repeating: 3, count: 32),
                revision: 1,
                name: "Other",
                members: [
                    GroupMember(aci: group.alice.party.aci, role: .admin),
                    GroupMember(aci: group.bob.party.aci, role: .member),
                ]
            )
        )
        let genuine = try group.groupEnvelope(group.lastBatch(), to: group.bob)
        let retagged = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: genuine.type,
            sourceAci: genuine.sourceAci,
            sourceDeviceId: genuine.sourceDeviceId,
            timestamp: genuine.timestamp,
            content: genuine.content,
            groupId: other
        )

        let outcome = try await group.bob.party.processor.process(retagged)

        if case .storedText = outcome {
            XCTFail("a fan-out re-tagged to another group was stored as a text: \(outcome)")
        }
        let snapshot = try group.bob.party.messages.snapshot(conversationID: otherConversation)
        XCTAssertFalse(snapshot.messages.contains { $0.body == "hello" }, "group A's text landed in group B")

        // The genuine tag still decrypts and lands in group A.
        guard case .storedText = try await group.bob.party.processor.process(genuine) else {
            return XCTFail("the correctly tagged fan-out no longer decrypts")
        }
    }
}
