import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.13-IOS: a linked device's `snapshotRequest` — one `sync` batch to the own aci, the request for device 1,
/// the padded filler for every other device the relay names (a linked device cannot list devices, so the 409 names
/// them), exactly one corrected retry, nothing sent from the primary.
final class MessageSenderSnapshotRequestTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The account whose own-aci PUT answers `responses` in order (default: accepted).
    private func account(
        puts responses: [RouteResponse] = [ProtocolFixture.accepted]
    ) async throws -> LinkedStateAccount {
        try await LinkedStateAccount.makeAskingForState(in: XCTUnwrap(directory), linkedPutResponses: responses)
    }

    private func putRoute(_ account: LinkedStateAccount) -> String {
        account.linked.putMessages(to: account.phone.aci)
    }

    /// A third device of the account whose bundle the relay serves for device 3.
    private func serveThirdDevice(_ account: LinkedStateAccount) async throws -> MessagingParty {
        let third = try MessagingFixture.party(
            "linked-3", in: XCTUnwrap(directory), aci: account.phone.aci, deviceId: 3,
            identity: account.phone.party.identity
        )
        let upload = try await MessagingFixture.publish(third)
        try account.linked.server.on(
            "GET /v1/keys/\(account.phone.aci)/3",
            MessagingFixture.bundle(upload, [
                MessagingFixture.device(upload, deviceId: 3, registrationId: third.registrationId),
            ])
        )
        return third
    }

    func testTheRequestIsOnePaddedSnapshotRequestForDevice1() async throws {
        let account = try await account()

        try await account.linked.sender.sendSnapshotRequest(timestamp: 1_800_000_900_000)

        let batches = try account.linked.batches(to: account.phone.aci)
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(batches.first?.messages.map(\.type), ["sync"])
        let batch = try XCTUnwrap(batches.first)
        let entry = try XCTUnwrap(batch.messages.first)
        let store = account.phone.party.store
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: account.phone.aci, deviceId: 2),
            localAddress: ProtocolAddress(name: account.phone.aci, deviceId: 1),
            sessionStore: store, identityStore: store, preKeyStore: store, signedPreKeyStore: store,
            kyberPreKeyStore: store, context: NullContext()
        )
        XCTAssertEqual(padded.count % 160, 0, "the request is padded like every content document")
        XCTAssertEqual(
            ContentDocument.decode(ContentPadding.unpad(padded)), .snapshotRequest(timestamp: 1_800_000_900_000)
        )
    }

    func testAnotherDeviceTheRelayNamesGetsTheFillerAfterExactlyOneCorrectedRetry() async throws {
        let account = try await account(puts: [
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
            ProtocolFixture.accepted,
        ])
        let third = try await serveThirdDevice(account)

        try await account.linked.sender.sendSnapshotRequest(timestamp: 5)

        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 2, "one 409, one corrected retry")
        let retry = try XCTUnwrap(account.linked.batches(to: account.phone.aci).last)
        XCTAssertEqual(retry.messages.map(\.destinationDeviceId), [1, 3])
        let entry = try XCTUnwrap(retry.messages.first { $0.destinationDeviceId == 3 })
        let store = third.party.store
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: account.phone.aci, deviceId: 2),
            localAddress: ProtocolAddress(name: account.phone.aci, deviceId: 3),
            sessionStore: store, identityStore: store, preKeyStore: store, signedPreKeyStore: store,
            kyberPreKeyStore: store, context: NullContext()
        )
        XCTAssertEqual(padded, ContentPadding.pad(MessageSender.snapshotFiller), "device 3 got more than the filler")
    }

    func testASecondRefusalEndsTheSendAfterTheOneRetry() async throws {
        let account = try await account(puts: [
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
        ])
        _ = try await serveThirdDevice(account)

        do throws(MessageSendFailure) {
            try await account.linked.sender.sendSnapshotRequest(timestamp: 5)
            XCTFail("a twice-refused request reported success")
        } catch {
            XCTAssertEqual(error, .deviceListRejected)
        }
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 2)
    }

    func testAStaleSessionIsArchivedAndRetriedOnce() async throws {
        let account = try await account(puts: [.json(410, #"{"staleDevices":[1]}"#), ProtocolFixture.accepted])

        try await account.linked.sender.sendSnapshotRequest(timestamp: 5)

        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 2)
        XCTAssertEqual(try account.linked.batches(to: account.phone.aci).last?.messages.map(\.destinationDeviceId), [1])
    }

    func testAPrimaryTheRelayNoLongerListsIsNoDevices() async throws {
        let account = try await account(puts: [.json(409, #"{"missingDevices":[],"extraDevices":[1]}"#)])

        do throws(MessageSendFailure) {
            try await account.linked.sender.sendSnapshotRequest(timestamp: 5)
            XCTFail("a request with no primary reported success")
        } catch {
            XCTAssertEqual(error, .noDevices)
        }
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 1, "no retry without a primary")
    }

    func testThePrimaryNeverAsksItself() async throws {
        let account = try await account()

        do throws(MessageSendFailure) {
            try await account.phone.sender.sendSnapshotRequest(timestamp: 5)
            XCTFail("the primary sent a snapshot request")
        } catch {
            XCTAssertEqual(error, .noDevices)
        }
        XCTAssertTrue(account.phone.server.requests(account.phone.putMessages(to: account.phone.aci)).isEmpty)
    }
}
