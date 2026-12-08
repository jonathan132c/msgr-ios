import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.19-IOS AC2 (receive half) over real parties: the phone (Alice's device 1) submits a group `sentSync` — the
/// documented wire bytes, docs/content-schema.md "Group sent sync" — through the production own-device fan-out
/// (`submitSync`), and her linked iOS device 2 processes the `sync` envelope. From the own aci it is ONE outgoing,
/// sent row in that group's conversation (a replay adds nothing); from any other aci it is refused before decrypting;
/// one naming a group device 2 does not hold writes nothing and invents no group. Before the fix device 2 only recorded
/// the guid: no row ever showed in the group.
final class GroupSentSyncReceiveTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
    /// `GET /devices`: the phone (1) and its linked device (2).
    private static let devices = [
        #"{"devices":[{"deviceId":1,"name":null,"created":1,"lastSeen":2},"#,
        #"{"deviceId":2,"name":null,"created":1,"lastSeen":2}]}"#,
    ].joined()

    /// The phone and its linked device 2: device 2 is served by `GET /keys` and listed by `GET /devices`, and the
    /// own-aci batch is accepted.
    private struct Account {
        let phone: MessagingParty
        let device2: MessagingParty
    }

    private func account() async throws -> Account {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try MessagingFixture.party(
            "device-2", in: root, aci: phone.aci, deviceId: 2, identity: phone.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        phone.server.on("GET /v1/devices", .json(200, Self.devices))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        return Account(phone: phone, device2: device2)
    }

    /// Device 2 holds the group (as the linked-device snapshot or a group key would have left it).
    private func holdGroup(on device: MessagingParty) throws -> String {
        try GroupStore(database: device.database).save(GroupRecord(
            id: Self.groupID,
            key: Data(repeating: 7, count: 32),
            revision: 1,
            name: "Tenants Union",
            members: [GroupMember(aci: device.aci, role: .admin, displayName: "Alice")]
        ))
    }

    /// The documented group sentSync of a text (canonical, sorted keys).
    private static func groupSync(_ body: String, timestamp: Int64, groupId: String = groupID) -> Data {
        let json = [
            #"{"content":{"body":"\#(body)","kind":"text","timestamp":\#(timestamp),"v":1},"#,
            #""groupId":"\#(groupId)","kind":"sentSync","timestamp":\#(timestamp),"v":1}"#,
        ].joined()
        return Data(json.utf8)
    }

    /// Submits `document` through the phone's own-device fan-out and returns device 2's envelope for it.
    private func syncEnvelope(_ document: Data, timestamp: Int64, account: Account) async throws -> IncomingEnvelope {
        let sent = try await account.phone.sender.submitSync(encoded: document, timestamp: timestamp)
        XCTAssertTrue(sent, "the fan-out found no other device")
        let batch = try XCTUnwrap(account.phone.batches(to: account.phone.aci).last)
        return try MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
    }

    private func count(_ database: MsgrDatabase, _ sql: String) throws -> Int {
        try database.queue.read { db in try Int.fetchOne(db, sql: sql) ?? -1 }
    }

    func testAnOwnGroupSentSyncIsOneOutgoingSentRowInThatGroupAndAReplayAddsNothing() async throws {
        let account = try await account()
        let device2 = account.device2
        let conversation = try holdGroup(on: device2)
        let envelope = try await syncEnvelope(
            Self.groupSync("see you at 7", timestamp: 1_800_000_780_000), timestamp: 1_800_000_780_000,
            account: account
        )

        let outcome = try await device2.processor.process(envelope)

        guard case let .applied(.storedSentSync(messageID, conversationID)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(conversationID, conversation, "not stored in the group's conversation")
        XCTAssertEqual(try MessagingFixture.column(device2.database, "body", messageID: messageID), "see you at 7")
        XCTAssertEqual(try MessagingFixture.column(device2.database, "direction", messageID: messageID), "outgoing")
        XCTAssertEqual(try MessagingFixture.column(device2.database, "status", messageID: messageID), "sent")
        XCTAssertEqual(
            try MessagingFixture.column(device2.database, "conversation_id", messageID: messageID) as String?,
            conversation
        )
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM conversations"), 1, "a 1:1 chat was filed")
        XCTAssertTrue(try device2.messages.unreadIncoming(conversationID: conversation).isEmpty, "ours, never unread")

        // The same guid again is a duplicate; the same document under a new guid converges to the one row.
        let duplicate = try await device2.processor.process(envelope)
        XCTAssertEqual(duplicate, .duplicate)
        let replay = try await syncEnvelope(
            Self.groupSync("see you at 7", timestamp: 1_800_000_780_000), timestamp: 1_800_000_780_000,
            account: account
        )
        let replayed = try await device2.processor.process(replay)
        XCTAssertEqual(replayed, .applied(.ignored), "a replayed copy is only recorded")
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM messages"), 1, "a replay added a row")
    }

    func testAGroupSentSyncFromAnotherAciIsRefusedBeforeDecrypting() async throws {
        let account = try await account()
        let device2 = account.device2
        _ = try holdGroup(on: device2)
        let real = try await syncEnvelope(
            Self.groupSync("I said this", timestamp: 9), timestamp: 9, account: account
        )
        let forged = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: real.type,
            sourceAci: UUID().uuidString.lowercased(),
            sourceDeviceId: 1,
            timestamp: real.timestamp,
            content: real.content
        )

        do {
            _ = try await device2.processor.process(forged)
            XCTFail("a foreign group sync was accepted")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }

        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM messages"), 0, "a foreign aci wrote a row")
        XCTAssertFalse(try device2.messages.isProcessed(guid: forged.guid))
        // The own device's real copy still decrypts afterwards: the refusal touched no session.
        guard case .applied(.storedSentSync) = try await device2.processor.process(real) else {
            return XCTFail("the own copy no longer applies")
        }
    }

    func testAGroupSentSyncNamingAGroupNotHeldWritesNothingAndInventsNoGroup() async throws {
        let account = try await account()
        let device2 = account.device2
        let envelope = try await syncEnvelope(
            Self.groupSync("to a group I never saw", timestamp: 11), timestamp: 11, account: account
        )

        let outcome = try await device2.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try device2.messages.isProcessed(guid: envelope.guid), "the guid was not recorded")
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM messages"), 0)
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM groups"), 0, "a placeholder group appeared")
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM conversations"), 0, "a conversation appeared")
    }

    /// A present `groupId` that is not one UUID is Unsupported — never re-read as a 1:1 copy (no destination), so the
    /// sync is only recorded.
    func testAGroupSentSyncWithAMalformedGroupIdIsOnlyRecorded() async throws {
        let account = try await account()
        let device2 = account.device2
        _ = try holdGroup(on: device2)
        let envelope = try await syncEnvelope(
            Self.groupSync("x", timestamp: 13, groupId: "not-a-group"), timestamp: 13, account: account
        )

        let outcome = try await device2.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertEqual(try count(device2.database, "SELECT COUNT(*) FROM messages"), 0)
    }
}
