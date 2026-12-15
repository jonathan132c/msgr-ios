import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-11.268-IOS: a peer device the relay reports as removed (409 `extraDevices`) or re-registered (410
/// `staleDevices`) on a send stops holding the lock banner, because its stored report goes with its session. Nothing
/// else drops a report: a 409 that only lists a missing device, a Reset secure session and another peer's chat keep
/// every row, and a later report from a live device with the dropped id still follows newest-wins.
///
/// The group send reaches the same `MessageSender.archive` seam from `correctGroupDevices`.
final class ScreenshotLockRemovedDeviceTests: XCTestCase {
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

    /// `GET /keys/{bob}/*` serves both of Bob's devices.
    private func serveBothDevices(_ account: Account) throws {
        try account.alice.server.on(
            account.everyDevice,
            MessagingFixture.bundle(account.upload, [
                MessagingFixture.device(account.upload, deviceId: 1, registrationId: account.bob.registrationId),
                MessagingFixture.device(account.upload2, deviceId: 2, registrationId: account.bob2.registrationId),
            ])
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

    private var counter: Int64 = 0

    /// Seeds one device's report through the production writer.
    private func report(
        _ locked: Bool,
        at timestamp: Int64,
        device: UInt32,
        from peer: MessagingParty,
        to alice: MessagingParty
    ) throws {
        counter += 1
        try alice.messages.applyScreenshotLockReport(
            peerAci: peer.aci,
            deviceId: device,
            locked: locked,
            timestamp: timestamp,
            guid: "report-\(counter)",
            receivedAt: 1
        )
    }

    /// `[device_id, locked, timestamp]` of every stored report of `alice`, ordered by device.
    private func rows(_ alice: MessagingParty) throws -> [[Int64]] {
        try alice.database.queue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT device_id, locked, timestamp FROM screenshot_lock_reports ORDER BY device_id"
            ).map { [$0["device_id"], $0["locked"], $0["timestamp"]] }
        }
    }

    private func flag(_ account: Account) throws -> (snapshot: Bool, query: Bool) {
        try (
            account.alice.messages.snapshot(conversationID: account.conversation).peerReportsScreenshotLock,
            account.alice.messages.peerReportsScreenshotLock(conversationID: account.conversation)
        )
    }

    // MARK: - A removed or re-registered device stops holding the banner

    func testA409ExtraDeviceDropsThatDevicesLockReport() async throws {
        let account = try await account()
        try serveBothDevices(account)
        account.alice.server.on(
            account.putRoute,
            .json(409, #"{"missingDevices":[],"extraDevices":[2]}"#),
            .json(200, "{}")
        )
        try report(true, at: 10, device: 2, from: account.bob2, to: account.alice)
        try report(false, at: 11, device: 1, from: account.bob, to: account.alice)
        let before = try flag(account)
        XCTAssertTrue(before.snapshot)
        XCTAssertTrue(before.query)

        try await account.alice.sender.sendText(conversationID: account.conversation, body: "one")

        let after = try flag(account)
        XCTAssertFalse(after.snapshot, "the removed device still holds the banner")
        XCTAssertFalse(after.query)
        XCTAssertEqual(try rows(account.alice), [[1, 0, 11]])
    }

    func testA410StaleDeviceDropsItsLockReportAndTheNextReportStillApplies() async throws {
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
        try report(true, at: 10, device: 1, from: account.bob, to: account.alice)
        XCTAssertTrue(try flag(account).query)

        try await account.alice.sender.sendText(conversationID: account.conversation, body: "second")

        let dropped = try flag(account)
        XCTAssertFalse(dropped.snapshot)
        XCTAssertFalse(dropped.query)
        XCTAssertEqual(try rows(account.alice), [])

        // The re-registered device reports again: it is a new row under the same newest-wins rule.
        try report(true, at: 5, device: 1, from: account.bob, to: account.alice)
        XCTAssertTrue(try flag(account).snapshot)
        XCTAssertEqual(try rows(account.alice), [[1, 1, 5]])
    }

    // MARK: - Nothing else drops a report

    func testA409MissingDeviceOnlyKeepsEveryReport() async throws {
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
        try report(true, at: 10, device: 1, from: account.bob, to: account.alice)

        try await account.alice.sender.sendText(conversationID: account.conversation, body: "both")

        XCTAssertEqual(try rows(account.alice), [[1, 1, 10]])
        XCTAssertTrue(try flag(account).snapshot)
    }

    func testResetSecureSessionKeepsLockReports() async throws {
        let account = try await account()
        try serveBothDevices(account)
        account.alice.server.on(account.putRoute, .json(200, "{}"))
        try await account.alice.sender.sendText(conversationID: account.conversation, body: "open sessions")
        try report(true, at: 10, device: 1, from: account.bob, to: account.alice)
        try report(true, at: 11, device: 2, from: account.bob2, to: account.alice)

        try await account.alice.sender.resetSecureSession(conversationID: account.conversation)
        try account.alice.party.store.archiveSessions(forName: account.bob.aci)

        XCTAssertEqual(try rows(account.alice), [[1, 1, 10], [2, 1, 11]])
        XCTAssertTrue(try flag(account).snapshot)
    }

    func testAnotherPeersReportIsUntouched() async throws {
        let account = try await account()
        let other = try MessagingFixture.party("other", in: XCTUnwrap(directory))
        let otherChat = try account.alice.conversations.openOrCreateDirectConversation(aci: other.aci)
        try serveBothDevices(account)
        account.alice.server.on(
            account.putRoute,
            .json(409, #"{"missingDevices":[],"extraDevices":[2]}"#),
            .json(200, "{}")
        )
        try report(true, at: 10, device: 2, from: other, to: account.alice)
        try report(true, at: 11, device: 2, from: account.bob2, to: account.alice)

        try await account.alice.sender.sendText(conversationID: account.conversation, body: "one")

        XCTAssertFalse(try flag(account).query, "Bob's device 2 report stayed")
        XCTAssertTrue(try account.alice.messages.peerReportsScreenshotLock(conversationID: otherChat))
        XCTAssertEqual(try rows(account.alice), [[2, 1, 10]])
    }
}
