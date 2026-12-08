import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.15-IOS AC2: a received `groupDisband` (1:1, envelope type ciphertext) through the production
/// `EnvelopeProcessor` and Bob's `GroupWiper` over his stub `GET /groups/{id}`:
/// 200 → nothing deleted; 404 → the group is wiped and nothing exists for the sender (no 1:1 conversation, no message
/// request, nothing to announce); 403 → dropped, nothing deleted; a network error → nothing deleted, the confirmation
/// kept and completed by the next connect's `retryPending`.
///
/// Red before the fix: the document decoded as Unsupported, so `process` stored an Unsupported row in a NEW 1:1
/// conversation with the sender — a message request — and no confirmation ever ran.
final class GroupDisbandReceiveTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func fixture() async throws -> GroupDisbandFixture {
        try await GroupDisbandFixture(in: XCTUnwrap(directory))
    }

    /// Processes the disband and waits for the confirmation it started (its own task) to finish.
    private func receiveDisband(_ fixture: GroupDisbandFixture) async throws -> EnvelopeOutcome {
        let envelope = try await fixture.disbandEnvelope()
        let outcome = try await fixture.bob.processor.process(envelope)
        await fixture.wiper.settle()
        XCTAssertTrue(try fixture.bob.messages.isProcessed(guid: envelope.guid), "the disband was not recorded")
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome), "the disband owes a notification")
        return outcome
    }

    func testA200KeepsEverything() async throws {
        let fixture = try await fixture()
        try fixture.serveGroup()

        let outcome = try await receiveDisband(fixture)

        XCTAssertEqual(outcome, .applied(.groupDisbandRecorded(groupID: GroupDisbandFixture.groupID)))
        XCTAssertEqual(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).count, 1, "no confirmation GET")
        try fixture.assertGroupKept()
        try fixture.assertNoDirectChatWithAlice()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [], "a 200 left the disband pending")
        let cancelled = await fixture.notifications.cancelled
        XCTAssertTrue(cancelled.isEmpty, "a 200 removed notifications")
    }

    func testA404WipesTheGroupAndLeavesNothingForTheSender() async throws {
        let fixture = try await fixture()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(404, "{}"))

        let outcome = try await receiveDisband(fixture)

        XCTAssertEqual(outcome, .applied(.groupDisbandRecorded(groupID: GroupDisbandFixture.groupID)))
        XCTAssertNil(try fixture.groups.group(id: GroupDisbandFixture.groupID), "the group was not wiped")
        XCTAssertTrue(try fixture.bob.messages.isGroupWiped(GroupDisbandFixture.groupID))
        XCTAssertEqual(try fixture.count("SELECT COUNT(*) FROM conversations"), 0, "a conversation remains")
        XCTAssertEqual(try fixture.count("SELECT COUNT(*) FROM messages"), 0, "a message or system row remains")
        try fixture.assertNoDirectChatWithAlice()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
        let cancelled = await fixture.notifications.cancelled
        XCTAssertEqual(cancelled, [[fixture.groupMessage]], "the wiped message's notifications were not removed")
    }

    func testA403DropsTheDocumentAndDeletesNothing() async throws {
        let fixture = try await fixture()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(403, "{}"))

        _ = try await receiveDisband(fixture)

        try fixture.assertGroupKept()
        try fixture.assertNoDirectChatWithAlice()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [], "a 403 left the disband pending")
        await fixture.wiper.retryPending()
        XCTAssertEqual(
            fixture.bob.server.requests(GroupDisbandFixture.groupRoute).count, 1, "a dropped disband was retried"
        )
    }

    /// The network error is NOT a drop: the disband stays pending (nothing deleted) and the next connect's retry —
    /// answered 404 this time — completes the wipe.
    func testANetworkErrorDeletesNothingAndTheNextConnectRetries() async throws {
        let fixture = try await fixture()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .transportFailure, .json(404, "{}"))

        _ = try await receiveDisband(fixture)

        try fixture.assertGroupKept()
        try fixture.assertNoDirectChatWithAlice()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [GroupDisbandFixture.groupID])

        let retried = await fixture.wiper.retryPending()

        XCTAssertEqual(retried, [GroupDisbandFixture.groupID: .wiped])
        XCTAssertEqual(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).count, 2)
        XCTAssertNil(try fixture.groups.group(id: GroupDisbandFixture.groupID))
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
    }

    /// Without a handler (the Notification Service Extension) the disband is only recorded; the app's next connect
    /// confirms it.
    func testWithoutAHandlerTheDisbandIsKeptForTheApp() async throws {
        let fixture = try await fixture()
        await fixture.bob.processor.setDisbandHandler(nil)
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(404, "{}"))

        _ = try await receiveDisband(fixture)

        XCTAssertTrue(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).isEmpty)
        try fixture.assertGroupKept()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [GroupDisbandFixture.groupID])
        let retried = await fixture.wiper.retryPending()
        XCTAssertEqual(retried, [GroupDisbandFixture.groupID: .wiped])
    }

    /// A retry pass that runs while a received disband's confirmation is still in flight (the drain's `afterDrain`
    /// retry) shares that confirmation instead of sending a second `GET /groups/{id}`.
    func testARetryDuringAnInFlightConfirmationSendsOneGet() async throws {
        let fixture = try await fixture()
        try fixture.serveGroup()
        let envelope = try await fixture.disbandEnvelope()

        _ = try await fixture.bob.processor.process(envelope)
        let retried = await fixture.wiper.retryPending()
        await fixture.wiper.settle()

        XCTAssertEqual(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).count, 1, "confirmed twice")
        XCTAssertTrue(retried.values.allSatisfy { $0 == .dropped }, "\(retried)")
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
        try fixture.assertGroupKept()
    }

    /// A disband naming a group this device does not hold is dropped guid-only: no GET, no pending row, no tombstone.
    func testADisbandForAnUnheldGroupIsDroppedWithoutAConfirmation() async throws {
        let fixture = try await fixture()
        let unheld = "00000000-0000-4000-8000-0000000000bb"
        fixture.bob.server.on("GET /v1/groups/\(unheld)", .json(404, "{}"))
        let envelope = try await fixture.disbandEnvelope(groupID: unheld)

        let outcome = try await fixture.bob.processor.process(envelope)
        await fixture.wiper.settle()

        XCTAssertEqual(outcome, .applied(.droppedForWipedGroup))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome))
        XCTAssertTrue(try fixture.bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertTrue(fixture.bob.server.requests("GET /v1/groups/\(unheld)").isEmpty, "a stranger's hint was asked")
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
        XCTAssertFalse(try fixture.bob.messages.isGroupWiped(unheld), "an unheld group was tombstoned")
        try fixture.assertNoDirectChatWithAlice()
        try fixture.assertGroupKept()
    }

    /// A disband from a sender who is not an active member of the held group is dropped the same way.
    func testADisbandFromANonMemberIsDroppedWithoutAConfirmation() async throws {
        let fixture = try await fixture()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(404, "{}"))
        try fixture.removeFromRoster(fixture.alice.aci)

        let outcome = try await receiveDisband(fixture)

        XCTAssertEqual(outcome, .applied(.droppedForWipedGroup))
        XCTAssertTrue(
            fixture.bob.server.requests(GroupDisbandFixture.groupRoute).isEmpty, "a non-member's hint was asked"
        )
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
        try fixture.assertGroupKept()
    }

    /// A second disband for a group already wiped is recorded guid-only, with no confirmation.
    func testADisbandForAWipedGroupIsDroppedWithoutAConfirmation() async throws {
        let fixture = try await fixture()
        try await fixture.wiper.wipe(groupID: GroupDisbandFixture.groupID)

        let outcome = try await receiveDisband(fixture)

        XCTAssertEqual(outcome, .applied(.droppedForWipedGroup))
        XCTAssertTrue(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).isEmpty)
        try fixture.assertNoDirectChatWithAlice()
        XCTAssertEqual(try fixture.bob.messages.pendingGroupDisbands(), [])
    }
}
