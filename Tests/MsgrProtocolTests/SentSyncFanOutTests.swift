import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.3-IOS own-device fan-out over real parties: the phone (Alice's device 1) sends "hi" to Bob, and — because
/// `GET /devices` answers devices 1 and 2 — also submits ONE `sync` entry for device 2 to `PUT /messages/{own aci}`,
/// whose content decrypts under device 2's identity to a `sentSync` wrapping the text document. Device 2's
/// `EnvelopeProcessor` stores it as an OUTGOING row; a sync from anyone else is refused.
final class SentSyncFanOutTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Account {
        let phone: MessagingParty
        let bob: MessagingParty
        /// The phone's conversation with Bob.
        let conversation: String
    }

    private static let getDevices = "GET /v1/devices"
    /// The text the AC5 send carries. Long enough that finding its bytes in the ciphertext means a leak, never chance:
    /// a 2-byte "hi" turns up somewhere in ~1.9 KB of random ciphertext about 3 % of the time.
    private static let syncedBody = "a sync body that ciphertext never contains by chance"

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    /// The phone (device 1) talking to Bob, with no other device.
    private func account() async throws -> Account {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try phone.conversations.openOrCreateDirectConversation(aci: bob.aci)
        return Account(phone: phone, bob: bob, conversation: conversation)
    }

    /// Another device of the phone's account: the phone's aci and identity (as provisioning gives it), its own
    /// database, registration id and prekeys.
    private func linkedDevice(_ id: Int, of phoneAci: String, identity: IdentityKeyPair) throws -> MessagingParty {
        try MessagingFixture.party(
            "device-\(id)",
            in: XCTUnwrap(directory),
            aci: phoneAci,
            deviceId: id,
            identity: identity
        )
    }

    // MARK: - AC5

    func testSendingToBobAlsoSendsOneSyncEntryForDevice2ThatDecryptsToASentSync() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try linkedDevice(2, of: phone.aci, identity: phone.party.identity)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        phone.server.on(Self.getDevices, Self.devices([1, 2]))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        let conversation = try phone.conversations.openOrCreateDirectConversation(aci: bob.aci)

        try await phone.sender.sendText(conversationID: conversation, body: Self.syncedBody)

        // The batch to Bob still goes, unchanged.
        let toBob = try XCTUnwrap(phone.batches(to: bob.aci).first)
        XCTAssertEqual(toBob.messages.map(\.destinationDeviceId), [1])
        // And one own-aci batch: exactly one sync entry, for device 2 (never device 1, the sender).
        let own = try phone.batches(to: phone.aci)
        XCTAssertEqual(own.count, 1)
        let sync = try XCTUnwrap(own.first)
        XCTAssertEqual(sync.messages.map(\.destinationDeviceId), [2])
        XCTAssertEqual(sync.messages.map(\.type), ["sync"])
        XCTAssertEqual(sync.messages.first?.destinationRegistrationId, try device2.registrationId)
        XCTAssertEqual(sync.timestamp, toBob.timestamp)
        XCTAssertNil(
            sync.messages.first?.content.range(of: Data(Self.syncedBody.utf8)),
            "the plaintext reached the server"
        )

        // Device 2's identity opens it to a canonical sentSync wrapping the original text document.
        let entry = try XCTUnwrap(sync.messages.first)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: phone.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: phone.aci, deviceId: 2),
            sessionStore: device2.party.store,
            identityStore: device2.party.store,
            preKeyStore: device2.party.store,
            signedPreKeyStore: device2.party.store,
            kyberPreKeyStore: device2.party.store,
            context: NullContext()
        )
        XCTAssertEqual(padded.count % 160, 0, "padded to a 160-byte multiple")
        let expected = ContentDocument.sentSync(
            destinationAci: bob.aci,
            timestamp: toBob.timestamp,
            content: .text(timestamp: toBob.timestamp, body: Self.syncedBody, quote: nil)
        )
        XCTAssertEqual(ContentPadding.unpad(padded), expected.encoded())
        XCTAssertEqual(ContentDocument.decode(ContentPadding.unpad(padded)), expected)
    }

    /// The other half: device 2's processor stores what the phone sent as an OUTGOING row in its conversation with
    /// Bob. Before MSGR-7.3-IOS a `sync` envelope was `.unsupportedEnvelopeType` (poison-acked, nothing stored).
    func testDevice2StoresTheSyncAsAnOutgoingMessageToBob() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try linkedDevice(2, of: phone.aci, identity: phone.party.identity)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        phone.server.on(Self.getDevices, Self.devices([1, 2]))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        let conversation = try phone.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try await phone.sender.sendText(conversationID: conversation, body: "hi")
        let sync = try XCTUnwrap(phone.batches(to: phone.aci).first)
        let envelope = try MessagingFixture.envelope(sync, from: phone, toDevice: 2)

        let outcome = try await device2.processor.process(envelope)

        guard case let .applied(.storedSentSync(messageID, conversationID)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(try MessagingFixture.column(device2.database, "body", messageID: messageID) as String?, "hi")
        XCTAssertEqual(
            try MessagingFixture.column(device2.database, "direction", messageID: messageID) as String?,
            "outgoing"
        )
        XCTAssertEqual(try MessagingFixture.column(device2.database, "status", messageID: messageID) as String?, "sent")
        XCTAssertEqual(try MessagingFixture.column(device2.database, "timestamp", messageID: messageID), sync.timestamp)
        XCTAssertEqual(
            try device2.messages.recipientAci(conversationID: conversationID),
            bob.aci,
            "stored in the conversation with Bob, not with the account itself"
        )
        XCTAssertFalse(
            device2.server.requests.contains {
                $0.httpMethod == "PUT" && $0.url?.path().hasPrefix("/v1/messages") == true
            },
            "a sync is never acknowledged with a delivery receipt"
        )
        // A redelivery of the same guid is a duplicate, never a second row.
        let replay = try await device2.processor.process(envelope)
        XCTAssertEqual(replay, .duplicate)
        // A sync that no longer decrypts (a fresh guid over the advanced ratchet) is only recorded, never a row.
        let stale = try await device2.processor.process(MessagingFixture.envelope(sync, from: phone, toDevice: 2))
        XCTAssertEqual(stale, .applied(.ignored))
        let rows = try await device2.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages")
        }
        XCTAssertEqual(rows, 1)
    }

    // MARK: - Device list and 409

    func testASingleDeviceAccountSendsNoSyncAndReadsTheListOnlyOncePerInterval() async throws {
        let account = try await account()
        account.phone.server.on(Self.getDevices, Self.devices([1]))

        try await account.phone.sender.sendText(conversationID: account.conversation, body: "one")
        try await account.phone.sender.sendText(conversationID: account.conversation, body: "two")

        XCTAssertTrue(try account.phone.batches(to: account.phone.aci).isEmpty, "no own-aci batch for one device")
        XCTAssertEqual(account.phone.server.requests(Self.getDevices).count, 1, "the list is cached between sends")
        XCTAssertEqual(try account.phone.batches(to: account.bob.aci).count, 2)
    }

    func testA409MissingDevicesForTheOwnAciRefreshesTheDeviceListAndRetriesOnce() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try linkedDevice(2, of: phone.aci, identity: phone.party.identity)
        let device3 = try linkedDevice(3, of: phone.aci, identity: phone.party.identity)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        for device in [device2, device3] {
            let upload = try await MessagingFixture.publish(device)
            try phone.server.on(
                "GET /v1/keys/\(phone.aci)/\(device.deviceId)",
                MessagingFixture.bundle(upload, [
                    MessagingFixture.device(upload, deviceId: device.deviceId, registrationId: device.registrationId),
                ])
            )
        }
        // The cached list predates device 3's link; the server says it is missing.
        phone.server.on(Self.getDevices, Self.devices([1, 2]), Self.devices([1, 2, 3]))
        phone.server.on(
            phone.putMessages(to: phone.aci),
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
            ProtocolFixture.accepted
        )

        let outcome = await phone.sender.syncSent(
            .text(timestamp: 7, body: "hi", quote: nil),
            to: bob.aci,
            timestamp: 7
        )

        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(phone.server.requests(Self.getDevices).count, 2, "the 409 re-read GET /devices")
        let batches = try phone.batches(to: phone.aci)
        XCTAssertEqual(batches.map { $0.messages.map(\.destinationDeviceId) }, [[2], [2, 3]])
        XCTAssertEqual(phone.server.requests("GET /v1/keys/\(phone.aci)/3").count, 1)
    }

    func testASecondRefusalFailsTheSyncButNeverTheSend() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try linkedDevice(2, of: phone.aci, identity: phone.party.identity)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        phone.server.on(Self.getDevices, Self.devices([1, 2]))
        phone.server.on(phone.putMessages(to: phone.aci), .json(410, #"{"staleDevices":[2]}"#))
        let conversation = try phone.conversations.openOrCreateDirectConversation(aci: bob.aci)

        let id = try await phone.sender.sendText(conversationID: conversation, body: "hi")

        XCTAssertEqual(try MessagingFixture.column(phone.database, "status", messageID: id) as String?, "sent")
        XCTAssertEqual(try phone.batches(to: phone.aci).count, 2, "exactly one retry")
        let outcome = await phone.sender.syncSent(.text(timestamp: 9, body: "x", quote: nil), to: bob.aci, timestamp: 9)
        XCTAssertEqual(outcome, .failed(.deviceListRejected))
    }

    func testALinkedDeviceNeverListsDevices() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try linkedDevice(2, of: phone.aci, identity: phone.party.identity)

        let others = await device2.sender.otherOwnDevices(forceRefresh: true)

        // MSGR-32.4-IOS replaces the old `[]` (which made a linked iPad send nothing at all): a linked device targets
        // the primary and learns the rest from the relay's 409 (LinkedSyncTargetsTests), but still never lists devices.
        XCTAssertEqual(others, [1])
        XCTAssertTrue(device2.server.requests.isEmpty, "GET /devices is the primary's alone")
    }

    // MARK: - Spoofing

    func testASyncEnvelopeFromAnotherAciIsRefusedBeforeDecrypting() async throws {
        let account = try await account()
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "sync",
            sourceAci: account.bob.aci,
            sourceDeviceId: 1,
            timestamp: 1,
            content: Data([1, 2, 3])
        )

        do {
            _ = try await account.phone.processor.process(envelope)
            XCTFail("a foreign sync was accepted")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }
    }

    func testASentSyncFromAnotherAciIsAnUnsupportedRowNeverOurs() async throws {
        let account = try await account()
        let bob = account.bob
        let phone = account.phone
        try await MessagingFixture.connect(bob, to: phone, upload: MessagingFixture.publish(phone))
        let forged = ContentDocument.sentSync(
            destinationAci: UUID().uuidString.lowercased(),
            timestamp: 5,
            content: .text(timestamp: 5, body: "I said this", quote: nil)
        )
        try await bob.sender.submit(forged, timestamp: 5, to: phone.aci)

        let outcome = try await phone.processor.process(MessagingFixture.lastEnvelope(from: bob, to: phone))

        guard case .applied(.storedUnsupported) = outcome else { return XCTFail("unexpected \(outcome)") }
        let outgoing = try await phone.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE direction = 'outgoing'")
        }
        XCTAssertEqual(outgoing, 0, "another account wrote a message as ours")
    }
}
