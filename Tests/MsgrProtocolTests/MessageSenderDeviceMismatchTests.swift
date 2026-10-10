import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC3 and its siblings: a 409 / 410 from `PUT /messages/{aci}` earns exactly one retry with the corrected device set.
final class MessageSenderDeviceMismatchTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice, and Bob's two devices (one account: one aci, one identity key), each with its published upload.
    private struct Account {
        let alice: MessagingParty
        let bob: MessagingParty
        let bob2: MessagingParty
        let upload: PreKeyUpload
        let upload2: PreKeyUpload
        let conversation: String

        var putRoute: String {
            alice.putMessages(to: bob.aci)
        }

        var everyDevice: String {
            "GET /v1/keys/\(bob.aci)/*"
        }

        func oneDevice(_ id: Int) -> String {
            "GET /v1/keys/\(bob.aci)/\(id)"
        }
    }

    private func account() async throws -> Account {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let identity = IdentityKeyPair.generate()
        let bob = try MessagingFixture.party("bob", in: root, identity: identity)
        let bob2 = try MessagingFixture.party("bob2", in: root, aci: bob.aci, deviceId: 2, identity: identity)
        let upload = try await MessagingFixture.publish(bob)
        let upload2 = try await MessagingFixture.publish(bob2)
        return try Account(
            alice: alice,
            bob: bob,
            bob2: bob2,
            upload: upload,
            upload2: upload2,
            conversation: alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        )
    }

    /// `GET /keys/{bob}/*` serves only Bob's device 1.
    private func serveDeviceOne(_ account: Account) throws {
        try account.alice.server.on(
            account.everyDevice,
            MessagingFixture.bundle(account.upload, [
                MessagingFixture.device(account.upload, deviceId: 1, registrationId: account.bob.registrationId),
            ])
        )
    }

    private func status(_ account: Account, _ id: String) throws -> String? {
        try MessagingFixture.column(account.alice.database, "status", messageID: id)
    }

    func testA409MissingDeviceFetchesOnlyThatDeviceAndTheRetryCarriesBoth() async throws {
        let account = try await account()
        let server = account.alice.server
        try serveDeviceOne(account)
        try server.on(
            account.oneDevice(2),
            MessagingFixture.bundle(account.upload2, [
                MessagingFixture.device(account.upload2, deviceId: 2, registrationId: account.bob2.registrationId),
            ])
        )
        server.on(
            account.putRoute,
            .json(409, #"{"missingDevices":[2],"extraDevices":[]}"#),
            .json(200, "{}")
        )

        let id = try await account.alice.sender.sendText(conversationID: account.conversation, body: "both")

        let batches = try account.alice.batches(to: account.bob.aci)
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0].messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(Set(batches[1].messages.map(\.destinationDeviceId)), [1, 2])
        XCTAssertEqual(batches[0].timestamp, batches[1].timestamp, "the retry is the same message")
        let registrationIds = Dictionary(
            uniqueKeysWithValues: batches[1].messages.map { ($0.destinationDeviceId, $0.destinationRegistrationId) }
        )
        XCTAssertEqual(registrationIds[1], try account.bob.registrationId)
        XCTAssertEqual(registrationIds[2], try account.bob2.registrationId)
        XCTAssertEqual(server.requests(account.oneDevice(2)).count, 1, "exactly one extra GET /keys/{aci}/2")
        XCTAssertEqual(server.requests(account.everyDevice).count, 1, "the retry did not re-fetch every device")
        XCTAssertEqual(try status(account, id), "sent")

        // Device 2 really can read its copy.
        let envelope = try MessagingFixture.envelope(batches[1], from: account.alice, toDevice: 2)
        account.bob2.server.on(account.bob2.putMessages(to: account.alice.aci), ProtocolFixture.accepted)
        guard case let .storedText(stored, _) = try await account.bob2.processor.process(envelope) else {
            return XCTFail("device 2 could not process its copy")
        }
        XCTAssertEqual(try MessagingFixture.column(account.bob2.database, "body", messageID: stored) as String?, "both")
    }

    func testA409ExtraDeviceArchivesItsSessionAndTheRetryOmitsIt() async throws {
        let account = try await account()
        let server = account.alice.server
        try server.on(
            account.everyDevice,
            MessagingFixture.bundle(account.upload, [
                MessagingFixture.device(account.upload, deviceId: 1, registrationId: account.bob.registrationId),
                MessagingFixture.device(account.upload2, deviceId: 2, registrationId: account.bob2.registrationId),
            ])
        )
        server.on(
            account.putRoute,
            .json(409, #"{"missingDevices":[],"extraDevices":[2]}"#),
            .json(200, "{}")
        )

        let id = try await account.alice.sender.sendText(conversationID: account.conversation, body: "one")

        let batches = try account.alice.batches(to: account.bob.aci)
        XCTAssertEqual(batches.map { $0.messages.map(\.destinationDeviceId).sorted() }, [[1, 2], [1]])
        XCTAssertEqual(try account.alice.party.store.activeSessionDeviceIds(for: account.bob.aci), [1])
        XCTAssertEqual(try status(account, id), "sent")
    }

    func testA410StaleDeviceArchivesRefetchesAndRetriesOnce() async throws {
        let account = try await account()
        let server = account.alice.server
        try serveDeviceOne(account)
        server.on(account.putRoute, .json(200, "{}"), .json(410, #"{"staleDevices":[1]}"#), .json(200, "{}"))
        try await account.alice.sender.sendText(conversationID: account.conversation, body: "first")
        try server.on(
            account.oneDevice(1),
            MessagingFixture.bundle(account.upload, [
                MessagingFixture.device(
                    account.upload,
                    deviceId: 1,
                    registrationId: account.bob.registrationId,
                    oneTime: 1
                ),
            ])
        )

        let id = try await account.alice.sender.sendText(conversationID: account.conversation, body: "second")

        let batches = try account.alice.batches(to: account.bob.aci)
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(server.requests(account.oneDevice(1)).count, 1)
        XCTAssertEqual(server.requests(account.everyDevice).count, 1)
        XCTAssertEqual(batches[2].messages.map(\.type), ["prekey"], "the retry starts a fresh session")
        XCTAssertEqual(try status(account, id), "sent")
    }

    func testASecond409ThrowsDeviceListRejectedWithoutAThirdSubmission() async throws {
        let account = try await account()
        let server = account.alice.server
        try serveDeviceOne(account)
        try server.on(
            account.oneDevice(2),
            MessagingFixture.bundle(account.upload2, [
                MessagingFixture.device(account.upload2, deviceId: 2, registrationId: account.bob2.registrationId),
            ])
        )
        server.on(account.putRoute, .json(409, #"{"missingDevices":[2],"extraDevices":[]}"#))

        var thrown: MessageSendFailure?
        do {
            try await account.alice.sender.sendText(conversationID: account.conversation, body: "never")
        } catch {
            thrown = error
        }

        XCTAssertEqual(thrown, .deviceListRejected)
        XCTAssertEqual(server.requests(account.putRoute).count, 2)
        let pending = try ProtocolFixture.rows(
            account.alice.database,
            "SELECT count(*) FROM messages WHERE direction = 'outgoing' AND status IS NULL"
        )
        XCTAssertEqual(pending, 1, "the unsent message stays pending")
    }
}
