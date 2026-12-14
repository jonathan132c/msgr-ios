import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS (REG-1, REG-4, REG-5): a linked device's own-aci sync batch. Its targets start at the primary
/// (`otherOwnDevices` was `[]` on any device id >= 2, so the iPad sent nothing), it NEVER lists devices
/// (`GET /v1/devices` is primary-only), and it learns the other devices from the relay's single 409 like
/// `sendSnapshotRequest` does, retrying exactly once.
final class LinkedSyncTargetsTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func account(puts: [RouteResponse] = [ProtocolFixture.accepted]) async throws -> LinkedStateAccount {
        try await LinkedStateAccount.makeAskingForState(in: XCTUnwrap(directory), linkedPutResponses: puts)
    }

    private func putRoute(_ account: LinkedStateAccount) -> String {
        account.linked.putMessages(to: account.phone.aci)
    }

    /// A third own device whose bundle the relay serves for device 3, under `identity` (the account's, by default).
    private func serveThirdDevice(_ account: LinkedStateAccount, foreignIdentity: Bool = false) async throws {
        let root = try XCTUnwrap(directory)
        let third = foreignIdentity
            ? try MessagingFixture.party("linked-3", in: root, aci: account.phone.aci, deviceId: 3)
            : try MessagingFixture.party(
                "linked-3", in: root, aci: account.phone.aci, deviceId: 3, identity: account.phone.party.identity
            )
        let upload = try await MessagingFixture.publish(third)
        try account.linked.server.on(
            "GET /v1/keys/\(account.phone.aci)/3",
            MessagingFixture.bundle(upload, [
                MessagingFixture.device(upload, deviceId: 3, registrationId: third.registrationId),
            ])
        )
    }

    private func block(_ account: LinkedStateAccount) async -> MessageSender.SyncOutcome {
        let timestamp = await account.linked.sender.accountStateTimestamp()
        return await account.linked.sender.syncAccountState(
            .blockSync(timestamp: timestamp, peerAci: LinkedIPad.bobAci, blocked: true)
        )
    }

    private func destinations(_ account: LinkedStateAccount) throws -> [[Int]] {
        try account.linked.batches(to: account.phone.aci).map { $0.messages.map(\.destinationDeviceId).sorted() }
    }

    func testALinkedDeviceTargetsThePrimaryWithoutListingDevices() async throws {
        let account = try await account()

        let outcome = await block(account)

        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(try destinations(account), [[1]])
        XCTAssertEqual(
            account.linked.server.requests(LinkedStateAccount.getDevices).count,
            0,
            "GET /devices is primary only"
        )
    }

    func testAMissingDeviceIsLearnedFromTheOne409AndRemembered() async throws {
        let account = try await account(puts: [
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#), ProtocolFixture.accepted,
            ProtocolFixture.accepted,
        ])
        try await serveThirdDevice(account)

        let first = await block(account)
        let second = await block(account)

        XCTAssertEqual([first, second], [.sent, .sent])
        XCTAssertEqual(
            try destinations(account),
            [[1], [1, 3], [1, 3]],
            "one 409, one corrected retry, then the learned list"
        )
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 3)
        let learned = await account.linked.sender.ownOtherDevices
        XCTAssertEqual(learned, [1, 3])
        XCTAssertEqual(account.linked.server.requests(LinkedStateAccount.getDevices).count, 0)
    }

    func testASecondRefusalFailsTheSendAfterTheOneRetry() async throws {
        let account = try await account(puts: [
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
            .json(409, #"{"missingDevices":[3],"extraDevices":[]}"#),
        ])
        try await serveThirdDevice(account)

        let outcome = await block(account)

        XCTAssertEqual(outcome, .failed(.deviceListRejected))
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 2)
    }

    func testAnExtraDeviceIsDroppedFromTheTargets() async throws {
        let account = try await account(puts: [
            .json(409, #"{"missingDevices":[3],"extraDevices":[1]}"#), ProtocolFixture.accepted,
        ])
        try await serveThirdDevice(account)

        let outcome = await block(account)

        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(try destinations(account), [[1], [3]])
        let learned = await account.linked.sender.ownOtherDevices
        XCTAssertEqual(learned, [3])
    }

    func testAStaleSessionIsArchivedAndTheTargetsKeptForTheRetry() async throws {
        let account = try await account(puts: [.json(410, #"{"staleDevices":[1]}"#), ProtocolFixture.accepted])

        let outcome = await block(account)

        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(try destinations(account), [[1], [1]])
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 2)
    }

    func testADeviceUnderAForeignIdentityKeyIsRefusedWithoutASession() async throws {
        let account = try await account(puts: [.json(409, #"{"missingDevices":[3],"extraDevices":[]}"#)])
        try await serveThirdDevice(account, foreignIdentity: true)

        let outcome = await block(account)

        XCTAssertEqual(outcome, .failed(.invalidBundle))
        XCTAssertEqual(account.linked.server.requests(putRoute(account)).count, 1, "nothing was sent after the refusal")
    }

    func testThePhonesTargetsStillComeFromGetDevices() async throws {
        let account = try await account()

        let others = await account.phone.sender.otherOwnDevices(forceRefresh: false)

        XCTAssertEqual(others, [2])
        XCTAssertEqual(account.phone.server.requests(LinkedStateAccount.getDevices).count, 1)
    }
}
