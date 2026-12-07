import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// The relay's group rule (msgr-server `storeGroupBatch`): a batch must address EVERY active member device except the
/// sending device itself — the sender's OTHER devices included. An account with a linked device (a desktop) could
/// never send to a group while the batch left its own aci out: the 409 named the own device, the one retry rebuilt
/// the same batch, and the send failed every time while members without a linked device sent fine.
final class GroupOwnDevicesSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testA409NamingTheSendersOwnLinkedDeviceIsAnsweredByAddressingIt() async throws {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let device2 = try MessagingFixture.party(
            "alice-desktop", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        alice.server.on(alice.putMessages(to: alice.aci), ProtocolFixture.accepted)
        alice.server.replace(
            group.putGroupMessages,
            .json(409, #"{"missingDevices":[{"aci":"\#(alice.aci)","deviceId":2}],"extraDevices":[]}"#),
            .json(200, "{}")
        )
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))

        try await alice.sender.sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)

        let retry = try group.lastBatch()
        let addressed = Set(retry.messages.map { "\($0.destinationAci):\($0.destinationDeviceId)" })
        XCTAssertTrue(addressed.contains("\(alice.aci):2"), "the retry still left the sender's linked device out")
        XCTAssertFalse(addressed.contains("\(alice.aci):1"), "the sending device addressed itself")
        XCTAssertEqual(
            retry.messages.first { $0.destinationAci == alice.aci }?.destinationRegistrationId,
            try device2.registrationId
        )
        XCTAssertTrue(
            try alice.batches(to: alice.aci).isEmpty,
            "a sender-key distribution went 1:1 to the sender's own aci"
        )
    }

    /// Once a session to the own linked device exists, the FIRST batch already addresses it (no 409 round trip).
    func testTheFirstBatchAddressesAnOwnDeviceThatHoldsASession() async throws {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let device2 = try MessagingFixture.party(
            "alice-desktop", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        try await alice.sender.establishSessions(alice.aci, deviceId: 2, local: alice.sender.localAddress())
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))

        try await alice.sender.sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)

        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, 1)
        let batch = try group.lastBatch()
        XCTAssertEqual(
            Set(batch.messages.map { "\($0.destinationAci):\($0.destinationDeviceId)" }),
            ["\(group.bob.party.aci):1", "\(group.carol.party.aci):1", "\(alice.aci):2"]
        )
    }

    /// The other side: the linked device receives its own account's batch item but holds no sender key for it (none
    /// goes to the own aci). It records the guid and is acked — never an Undecryptable row in some conversation.
    func testAnOwnDeviceDropsItsAccountsUnreadableGroupItemWithoutARow() async throws {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let device2 = try MessagingFixture.party(
            "alice-desktop", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        try await alice.sender.establishSessions(alice.aci, deviceId: 2, local: alice.sender.localAddress())
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await alice.sender.sendGroupText(conversationID: conversation, body: "hello", groups: group.alice.groups)
        let batch = try group.lastBatch()
        let item = try XCTUnwrap(batch.messages.first { $0.destinationAci == alice.aci })
        let envelope = IncomingEnvelope(
            guid: "g-own-group",
            type: item.type,
            sourceAci: alice.aci,
            sourceDeviceId: alice.deviceId,
            timestamp: batch.timestamp,
            content: item.content,
            groupId: group.id
        )

        let outcome = try await device2.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try device2.messages.isProcessed(guid: "g-own-group"))
        let rows = try await device2.party.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1
        }
        XCTAssertEqual(rows, 0, "an own-aci group item left a row")
    }
}
