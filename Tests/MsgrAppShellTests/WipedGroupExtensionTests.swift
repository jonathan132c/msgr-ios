import Foundation
import GRDB
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrNotificationService
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-33.15-IOS AC4 through the Notification Service Extension's production entry point: an alert push whose drain
/// finds only a group-tagged envelope for a WIPED group acks it and completes SILENTLY — no notification — and stores
/// nothing; a `groupDisband` reaching the extension is recorded for the app's next connect (the extension never sends
/// the confirmation GET) and also shows nothing.
///
/// Red before the fix: the wiped group's envelope failed to decrypt (its sender keys are gone), was stored as an
/// Undecryptable row and the push showed the ORIGINAL alert; the disband was an Unsupported row (original alert too).
@MainActor
final class WipedGroupExtensionTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    private func count(_ fixture: VoIPPushFixture, _ table: String) throws -> Int {
        try fixture.bob.database.queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }

    func testAWipedGroupsEnvelopeIsAckedAndShowsNoNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let groupID = UUID().uuidString.lowercased()
        try fixture.messages.wipeGroup(id: groupID)
        let conversationsBefore = try count(fixture, "conversations")
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds,
            content: Data(repeating: 0x42, count: 64),
            groupId: groupID
        )
        try fixture.serve([envelope])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1, "not acked")
        XCTAssertTrue(try fixture.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try count(fixture, "messages"), 0, "a row (Undecryptable?) was stored")
        XCTAssertEqual(try count(fixture, "conversations"), conversationsBefore, "a conversation was created")
        XCTAssertEqual(try count(fixture, "groups"), 0, "the group was recreated")
    }

    func testADisbandReachingTheExtensionIsKeptForTheAppAndShowsNoNotification() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let groupID = UUID().uuidString.lowercased()
        // Bob holds the group with Alice as its admin: only an active member's disband is recorded.
        try GroupStore(database: fixture.bob.database).save(
            GroupRecord(
                id: groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants",
                members: [GroupMember(aci: fixture.aliceAci, role: .admin)]
            )
        )
        let conversationsBefore = try count(fixture, "conversations")
        let disband = try await fixture.sealedDocument(
            .groupDisband(groupId: groupID, timestamp: fixture.clock.milliseconds)
        )
        try fixture.serve([disband])

        let delivered = await harness.deliver()

        assertIsSilent(delivered)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(disband.guid)").count, 1, "not acked")
        XCTAssertEqual(try fixture.messages.pendingGroupDisbands(), [groupID])
        XCTAssertTrue(fixture.bob.server.requests("GET /v1/groups/\(groupID)").isEmpty, "the extension confirmed")
        XCTAssertEqual(try count(fixture, "messages"), 0)
        XCTAssertEqual(try count(fixture, "conversations"), conversationsBefore, "a 1:1 conversation was created")
    }
}
