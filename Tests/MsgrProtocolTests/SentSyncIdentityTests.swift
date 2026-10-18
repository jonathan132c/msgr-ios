import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.3-IOS own-device sync is bound to this device's IDENTITY KEY, never to the relay-asserted aci: every real
/// linked device holds the phone's identity key pair (the provisioning envelope carries it), so a bundle for the own
/// aci under any other key is a ghost device (never installed, never sent a copy), and a `sync` envelope whose sender
/// identity is any other key is only recorded as processed (never stored as an outgoing row).
final class SentSyncIdentityTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let getDevices = "GET /v1/devices"

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    private static let forged = ContentDocument.sentSync(
        destinationAci: UUID().uuidString.lowercased(),
        timestamp: 5,
        content: .text(timestamp: 5, body: "I said this", quote: nil)
    )

    private static func address(_ party: MessagingParty) throws -> ProtocolAddress {
        try ProtocolAddress(name: party.aci, deviceId: XCTUnwrap(UInt32(exactly: party.deviceId)))
    }

    /// `from` starts a session with `to` straight from `to`'s published bundle (no MessageSender, no checks).
    private static func startSession(from: MessagingParty, to: MessagingParty) async throws {
        let upload = try await MessagingFixture.publish(to)
        let served = try MsgrAPI.PreKeyBundle(
            identityKey: upload.identityKey,
            devices: [MessagingFixture.device(upload, deviceId: to.deviceId, registrationId: to.registrationId)]
        )
        for (_, bundle) in try WireBundle.bundles(from: served) {
            try processPreKeyBundle(
                bundle,
                for: address(to),
                ourAddress: address(from),
                sessionStore: from.party.store,
                identityStore: from.party.store,
                now: Date(),
                context: NullContext()
            )
        }
    }

    /// `document` encrypted by `from` over its session with `to`, delivered as an own-aci `sync` envelope.
    private static func syncEnvelope(
        _ document: ContentDocument,
        from: MessagingParty,
        to: MessagingParty
    ) throws -> (IncomingEnvelope, CiphertextMessage.MessageType) {
        let ciphertext = try signalEncrypt(
            message: ContentPadding.pad(document.encoded()),
            for: address(to),
            localAddress: address(from),
            sessionStore: from.party.store,
            identityStore: from.party.store,
            now: Date(),
            context: NullContext()
        )
        let envelope = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "sync",
            sourceAci: from.aci,
            sourceDeviceId: from.deviceId,
            timestamp: 5,
            content: ciphertext.serialize()
        )
        return (envelope, ciphertext.messageType)
    }

    private static func messageCount(_ party: MessagingParty) async throws -> Int? {
        try await party.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages")
        }
    }

    // MARK: - Send side

    func testAGhostOwnDeviceUnderAForeignIdentityGetsNoSessionAndNoCopy() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        // The relay's ghost: the phone's aci, but its OWN identity key (no provisioning ever gave it the phone's).
        let ghost = try MessagingFixture.party("ghost", in: root, aci: phone.aci, deviceId: 3)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        let ghostUpload = try await MessagingFixture.publish(ghost)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/3",
            MessagingFixture.bundle(ghostUpload, [
                MessagingFixture.device(ghostUpload, deviceId: 3, registrationId: ghost.registrationId),
            ])
        )
        phone.server.on(Self.getDevices, Self.devices([1, 3]))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)

        let outcome = await phone.sender.syncSent(
            .text(timestamp: 7, body: "hi", quote: nil),
            to: bob.aci,
            timestamp: 7
        )

        XCTAssertEqual(outcome, .failed(.invalidBundle))
        XCTAssertTrue(try phone.batches(to: phone.aci).isEmpty, "a copy was encrypted to the ghost's key")
        let ghostAddress = try Self.address(ghost)
        XCTAssertNil(try phone.party.store.loadSession(for: ghostAddress, context: NullContext()))
        XCTAssertNil(try phone.party.store.identity(for: ghostAddress, context: NullContext()))
    }

    // MARK: - Receive side

    func testAPreKeySyncUnderAForeignIdentityIsOnlyRecordedNeverStored() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let forger = try MessagingFixture.party("forger", in: root, aci: phone.aci, deviceId: 3)
        try await Self.startSession(from: forger, to: phone)
        let (envelope, type) = try Self.syncEnvelope(Self.forged, from: forger, to: phone)
        XCTAssertEqual(type, .preKey)

        let outcome = try await phone.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        let rows = try await Self.messageCount(phone)
        XCTAssertEqual(rows, 0, "the relay wrote a message as ours")
        XCTAssertTrue(try phone.messages.isProcessed(guid: envelope.guid), "recorded, so the caller acks it")
    }

    func testAWhisperSyncFromASessionUnderAForeignIdentityIsOnlyRecordedNeverStored() async throws {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let forger = try MessagingFixture.party("forger", in: root, aci: phone.aci, deviceId: 3)
        // The phone holds a session with the forger (its stored identity is the forger's key), and the forger has
        // answered it, so its next message is a plain SignalMessage carrying no identity key.
        try await Self.startSession(from: phone, to: forger)
        let (opening, _) = try Self.syncEnvelope(.text(timestamp: 1, body: "x", quote: nil), from: phone, to: forger)
        _ = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: opening.content),
            from: Self.address(phone),
            localAddress: Self.address(forger),
            sessionStore: forger.party.store,
            identityStore: forger.party.store,
            preKeyStore: forger.party.store,
            signedPreKeyStore: forger.party.store,
            kyberPreKeyStore: forger.party.store,
            context: NullContext()
        )
        let (envelope, type) = try Self.syncEnvelope(Self.forged, from: forger, to: phone)
        XCTAssertEqual(type, .whisper)

        let outcome = try await phone.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        let rows = try await Self.messageCount(phone)
        XCTAssertEqual(rows, 0, "the relay wrote a message as ours")
        XCTAssertTrue(try phone.messages.isProcessed(guid: envelope.guid), "recorded, so the caller acks it")
    }
}
