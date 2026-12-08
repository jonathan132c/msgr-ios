import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.15-IOS AC4 through the production `EnvelopeProcessor`: a group-tagged envelope for a wiped group is acked
/// (its guid recorded, the outcome announce-free) and dropped — never recreating the group, never a 1:1 conversation,
/// and NOT degraded into an Undecryptable row (the group's sender keys are gone, so decrypting it would fail).
///
/// Red before the fix: the group-tagged item failed to decrypt and was stored as an Undecryptable row in a NEW 1:1
/// conversation with its sender; a 1:1 `groupKey` naming the group recreated it as an untitled placeholder.
final class WipedGroupEnvelopeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func wipedFixture() async throws -> GroupDisbandFixture {
        let fixture = try await GroupDisbandFixture(in: XCTUnwrap(directory))
        try await fixture.wiper.wipe(groupID: GroupDisbandFixture.groupID)
        return fixture
    }

    private func assertNothingRecreated(
        _ fixture: GroupDisbandFixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let group = try fixture.groups.group(id: GroupDisbandFixture.groupID)
        XCTAssertNil(group, "the group came back", file: file, line: line)
        let conversations = try fixture.count("SELECT COUNT(*) FROM conversations")
        XCTAssertEqual(conversations, 0, "a conversation was created", file: file, line: line)
        let rows = try fixture.count("SELECT COUNT(*) FROM messages")
        XCTAssertEqual(rows, 0, "a row (Undecryptable?) was written", file: file, line: line)
    }

    func testAGroupTaggedEnvelopeForAWipedGroupIsAckedAndDropped() async throws {
        let fixture = try await wipedFixture()
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.alice.aci,
            sourceDeviceId: 1,
            timestamp: 5,
            content: Data(repeating: 0x33, count: 64),
            groupId: GroupDisbandFixture.groupID
        )

        let outcome = try await fixture.bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.droppedForWipedGroup))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome), "a dropped envelope owes a notification")
        XCTAssertTrue(try fixture.bob.messages.isProcessed(guid: envelope.guid), "not recorded, so never acked")
        try assertNothingRecreated(fixture)
    }

    /// A real 1:1 `groupKey` from a former member naming the wiped group: decrypted (the session stays in step),
    /// then dropped — no placeholder group.
    func testAGroupKeyNamingAWipedGroupDoesNotRecreateIt() async throws {
        let fixture = try await wipedFixture()
        try await fixture.alice.sender.submit(
            .groupKey(groupId: GroupDisbandFixture.groupID, key: Data(repeating: 9, count: 32), revision: 5),
            timestamp: fixture.alice.sender.nextTimestamp(),
            to: fixture.bob.aci
        )
        let envelope = try MessagingFixture.lastEnvelope(from: fixture.alice, to: fixture.bob)

        let outcome = try await fixture.bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.droppedForWipedGroup))
        XCTAssertTrue(try fixture.bob.messages.isProcessed(guid: envelope.guid))
        try assertNothingRecreated(fixture)
    }
}
