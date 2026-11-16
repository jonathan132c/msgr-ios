import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS AC1 over the PRODUCTION path: a controlled second device of the account sends `snapshotRequest`
/// through the phone's real `EnvelopeProcessor` (own aci + identity binding) → `LinkedStateSnapshotCoordinator`
/// (primary-only, `GET /devices` roster) → `LinkedStateInventoryStore` over a seeded real encrypted database →
/// `MessageSender.sendSnapshotChunk` (LibSignalClient, envelope type `sync`). The peer decrypts the captured relay
/// traffic with its own real session and reconstructs exactly the seeded state. Every refusal sends nothing.
final class LinkedStateSnapshotFlowTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func account() async throws -> LinkedStateAccount {
        try await LinkedStateAccount.make(in: XCTUnwrap(directory))
    }

    // MARK: - The production path

    func testALinkedDeviceRequestReconstructsTheSeededStateFromTheRelayCiphertext() async throws {
        let account = try await account()
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))

        let outcome = try await account.process(account.request())

        XCTAssertEqual(outcome, .applied(.ignored), "a request is recorded, never a message row")
        XCTAssertEqual(account.outcomes.all, [.sent(snapshotId: "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e", chunks: 1)])
        XCTAssertEqual(account.phone.server.requests(LinkedStateAccount.getDevices).count, 1, "roster read at response")
        let batches = try account.chunkBatches()
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.messages.map(\.destinationDeviceId), [2], "only the requester is addressed")
        XCTAssertEqual(batches.first?.messages.map(\.type), ["sync"])

        var reassembler = LinkedStateReassembler()
        let snapshots = try account.openedChunks().compactMap { reassembler.accept($0) }
        XCTAssertEqual(snapshots, [LinkedStateFixture.expected(ownAci: account.phone.aci)])
        XCTAssertEqual(
            snapshots.first?.encoded(),
            try LinkedStateSnapshot(LinkedStateInventoryStore(database: account.phone.database).read()).encoded(),
            "the bytes the peer reassembled are the production encoder's bytes of the stores"
        )
        let rows = try ProtocolFixture.rows(account.phone.database, "SELECT count(*) FROM messages")
        XCTAssertEqual(rows, 1, "only the seeded history row; the request wrote none")
    }

    /// The relay requires every other own device in an own-aci batch: a third device gets the `{"v":1}` filler,
    /// never the chunk, and its own client reads it as nothing.
    func testAnotherLinkedDeviceGetsOnlyTheFillerNeverTheState() async throws {
        let account = try await account()
        let root = try XCTUnwrap(directory)
        let third = try MessagingFixture.party(
            "linked-3", in: root, aci: account.phone.aci, deviceId: 3, identity: account.phone.party.identity
        )
        let upload3 = try await MessagingFixture.publish(third)
        try account.phone.server.on(
            "GET /v1/keys/\(account.phone.aci)/3",
            MessagingFixture.bundle(upload3, [
                MessagingFixture.device(upload3, deviceId: 3, registrationId: third.registrationId),
            ])
        )
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2, 3]))

        _ = try await account.process(account.request())

        let batch = try XCTUnwrap(account.chunkBatches().first)
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [2, 3])
        // The third device opens its entry with its own session: the padded filler, nothing else.
        let entry = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == 3 })
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: account.phone.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: account.phone.aci, deviceId: 3),
            sessionStore: third.party.store, identityStore: third.party.store, preKeyStore: third.party.store,
            signedPreKeyStore: third.party.store, kyberPreKeyStore: third.party.store, context: NullContext()
        )
        XCTAssertEqual(padded, ContentPadding.pad(MessageSender.snapshotFiller))
        XCTAssertEqual(ContentDocument.decode(ContentPadding.unpad(padded)), .unsupported(timestamp: nil))
        // Device 2's own iOS processor also only records a chunk: iOS never imports a snapshot.
        let linkedOutcome = try await account.linked.processor.process(
            MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
        )
        XCTAssertEqual(linkedOutcome, .applied(.ignored))
    }

    // MARK: - Off the delivery gate

    /// The response's network work (roster read, up to 1024 chunk PUTs) never runs inside the delivery FIFO gate:
    /// `process` returns, so the request can be acked and the next envelope handled, while the roster read is still
    /// unanswered. A re-request from the same device while its response is in flight is dropped, not answered twice.
    func testProcessReturnsWhileTheResponseIsStillInFlight() async throws {
        let account = try await account()
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))
        let rosterParked = expectation(description: "the response's roster read is parked")
        account.phone.server.hold(LinkedStateAccount.getDevices) { rosterParked.fulfill() }
        let envelope = try await account.request()
        let processed = expectation(description: "process returned with the roster read unanswered")
        let processor = account.phone.processor
        let processing = Task {
            let outcome = try await processor.process(envelope)
            processed.fulfill()
            return outcome
        }

        await fulfillment(of: [rosterParked, processed], timeout: 10)
        XCTAssertTrue(account.outcomes.all.isEmpty, "the response finished before process returned")
        let outcome = try await processing.value
        XCTAssertEqual(outcome, .applied(.ignored))

        let again = try await account.phone.processor.process(account.request(timestamp: 78))
        XCTAssertEqual(again, .applied(.ignored))
        XCTAssertEqual(account.outcomes.all, [.refused(.alreadyResponding)], "a re-request was not dropped")
        account.phone.server.release(LinkedStateAccount.getDevices)
        await account.coordinator.waitUntilIdle()

        XCTAssertEqual(account.outcomes.all, [
            .refused(.alreadyResponding),
            .sent(snapshotId: "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e", chunks: 1),
        ])
        XCTAssertEqual(account.phone.server.requests(LinkedStateAccount.getDevices).count, 1)
        XCTAssertEqual(try account.chunkBatches().count, 1, "one response, one chunk batch")
    }

    // MARK: - Refusals: nothing is sent

    func testASyncRequestFromAnotherAccountIsRefusedBeforeDecryptingAndSendsNothing() async throws {
        let account = try await account()
        let root = try XCTUnwrap(directory)
        let stranger = try MessagingFixture.party("stranger", in: root)
        try await MessagingFixture.connect(stranger, to: account.phone, upload: MessagingFixture.publish(account.phone))
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))
        try await stranger.sender.submit(
            encoded: ContentDocument.snapshotRequest(timestamp: 5).encoded(),
            timestamp: 5,
            to: account.phone.aci,
            envelopeType: "sync"
        )
        let envelope = try MessagingFixture.lastEnvelope(from: stranger, to: account.phone)

        do {
            _ = try await account.phone.processor.process(envelope)
            XCTFail("a foreign account's sync was accepted")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }
        try assertNothingSent(account)
    }

    func testARequestOutsideASyncEnvelopeIsAnUnsupportedRowAndSendsNothing() async throws {
        let account = try await account()
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))

        let outcome = try await account.process(account.request(envelopeType: nil))

        guard case .applied(.storedUnsupported) = outcome else { return XCTFail("unexpected \(outcome)") }
        try assertNothingSent(account)
    }

    func testARevokedOrUnlinkedRequesterGetsNothing() async throws {
        let account = try await account()
        // Device 2 was unlinked after it sent the request: the roster read at response time no longer lists it.
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1]))

        _ = try await account.process(account.request())

        XCTAssertEqual(account.outcomes.all, [.refused(.requesterNotLinked)])
        XCTAssertTrue(try account.chunkBatches().isEmpty)
    }

    func testAnUnreadableRosterSendsNothing() async throws {
        let account = try await account()
        account.phone.server.on(LinkedStateAccount.getDevices, ProtocolFixture.serverError(500, code: "INTERNAL"))

        _ = try await account.process(account.request())

        XCTAssertEqual(account.outcomes.all, [.refused(.rosterUnavailable)])
        XCTAssertTrue(try account.chunkBatches().isEmpty)
    }

    /// A linked device is never a producer: the same request reaching device 2 (from the phone) sends nothing and does
    /// not even read the roster.
    func testANonPrimaryDeviceNeverAnswers() async throws {
        let account = try await account()
        let linked = account.linked
        let coordinator = LinkedStateSnapshotCoordinator(
            sender: linked.sender,
            inventory: LinkedStateInventoryStore(database: linked.database),
            client: linked.server.client
        )
        let outcomes = OutcomeRecorder()
        await coordinator.observeOutcomes { outcomes.record($0) }
        await linked.processor.setSnapshotHandler(coordinator)
        let linkedUpload = try XCTUnwrap(ProtocolFixture.uploads(linked.server).first)
        try account.phone.server.on(
            "GET /v1/keys/\(account.phone.aci)/*",
            MessagingFixture.bundle(linkedUpload, [
                MessagingFixture.device(linkedUpload, deviceId: 2, registrationId: linked.registrationId),
            ])
        )
        try await account.phone.sender.submit(
            encoded: ContentDocument.snapshotRequest(timestamp: 9).encoded(),
            timestamp: 9,
            to: account.phone.aci,
            envelopeType: "sync"
        )
        let sent = try XCTUnwrap(account.phone.batches(to: account.phone.aci).last)
        let requestCount = linked.server.requests.count

        let outcome = try await linked.processor.process(MessagingFixture.envelope(
            sent,
            from: account.phone,
            toDevice: 2
        ))
        await coordinator.waitUntilIdle()

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertEqual(outcomes.all, [.refused(.notPrimary)])
        XCTAssertEqual(linked.server.requests.count, requestCount, "no roster read, no send")
    }

    /// The roster names a device whose bundle is under another identity (a relay-made ghost): no session, no send.
    func testAGhostDeviceOnTheRosterGetsNoSessionAndNoChunk() async throws {
        let account = try await account()
        let root = try XCTUnwrap(directory)
        let ghost = try MessagingFixture.party("ghost", in: root, aci: account.phone.aci, deviceId: 3)
        let ghostUpload = try await MessagingFixture.publish(ghost)
        try account.phone.server.on(
            "GET /v1/keys/\(account.phone.aci)/3",
            MessagingFixture.bundle(ghostUpload, [
                MessagingFixture.device(ghostUpload, deviceId: 3, registrationId: ghost.registrationId),
            ])
        )
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2, 3]))

        _ = try await account.process(account.request())

        XCTAssertEqual(account.outcomes.all, [.failed(.invalidBundle)])
        XCTAssertTrue(try account.chunkBatches().isEmpty)
    }

    // MARK: - Hygiene

    func testNoSeededPlaintextOrKeyReachesTheRelayOrAnyLog() async throws {
        let account = try await account()
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))

        let capture = try ProcessLogCapture()
        _ = try await account.process(account.request())
        var reassembler = LinkedStateReassembler()
        let snapshots = try account.openedChunks().compactMap { reassembler.accept($0) }
        let captured = try await capture.finish()

        XCTAssertEqual(snapshots.count, 1, "the path ran to a complete snapshot")
        let identity = account.phone.party.identity
        // The private half only: a PreKeySignalMessage carries the (public) identity key by design.
        let keys = [identity.privateKey.serialize(), identity.serialize()]
        for secret in LinkedStateFixture.secrets + keys {
            for traffic in account.relayTraffic {
                XCTAssertNil(traffic.range(of: secret), "seeded plaintext or key bytes reached the relay")
            }
            if let text = String(bytes: secret, encoding: .utf8) {
                XCTAssertFalse(captured.all.contains(text), "seeded plaintext reached a log")
            }
            XCTAssertFalse(captured.all.contains(secret.base64EncodedString()), "key material reached a log")
        }
    }

    private func assertNothingSent(_ account: LinkedStateAccount, line: UInt = #line) throws {
        let file: StaticString = #filePath
        XCTAssertTrue(try account.chunkBatches().isEmpty, "a snapshot chunk was sent", file: file, line: line)
        XCTAssertTrue(
            account.phone.server.requests(LinkedStateAccount.getDevices).isEmpty,
            "the roster was read for a refused request",
            file: file,
            line: line
        )
        XCTAssertTrue(account.outcomes.all.isEmpty, "the request reached the coordinator", file: file, line: line)
    }
}

// MARK: - Off the coordinator actor

extension LinkedStateSnapshotFlowTests {
    /// MSGR-11.64-IOS: the response's synchronous section (the one-transaction read, the encode, the snapshot id, the
    /// timestamp and the chunking) runs OFF the coordinator actor, so a `receive` the delivery gate makes meanwhile is
    /// never blocked behind it. The section is parked inside `makeSnapshotId` (its only synchronous seam); a re-request
    /// from the same device must still reach the actor and be dropped as `.alreadyResponding` while it is parked.
    func testReceiveReturnsWhileTheSnapshotWorkIsParked() async throws {
        let park = SnapshotIdPark()
        defer { park.release() }
        let account = try await LinkedStateAccount.make(
            in: XCTUnwrap(directory),
            makeSnapshotId: { park.next() }
        )
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))
        let parked = expectation(description: "the response's synchronous section is parked")
        park.onPark = { parked.fulfill() }
        let request = IncomingSnapshotRequest(sourceDeviceId: 2, timestamp: 77)
        let coordinator = account.coordinator

        await coordinator.receive(request)
        await fulfillment(of: [parked], timeout: 10)
        let received = expectation(description: "a second receive returned while the section is parked")
        let second = Task {
            await coordinator.receive(request)
            received.fulfill()
        }
        await fulfillment(of: [received], timeout: 5)
        XCTAssertEqual(
            account.outcomes.all,
            [.refused(.alreadyResponding)],
            "the re-request did not reach the actor, or the parked response finished early"
        )

        park.release()
        await second.value
        await coordinator.waitUntilIdle()
        XCTAssertEqual(account.outcomes.all, [
            .refused(.alreadyResponding),
            .sent(snapshotId: "00000000-0000-4000-8000-000000000001", chunks: 1),
        ])
        XCTAssertEqual(account.phone.server.requests(LinkedStateAccount.getDevices).count, 1)
        XCTAssertEqual(try account.chunkBatches().count, 1, "one response, one chunk batch")
    }
}

/// A `makeSnapshotId` that parks its FIRST call (signalling `onPark`, then blocking until `release()`) so a test can
/// hold the coordinator's synchronous section open; every call returns a distinct lowercase UUID (call n ends in n).
/// `release()` is idempotent and is also called from the test's `defer`, so a red run never leaves a thread blocked.
private final class SnapshotIdPark: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var calls = 0
    private var released = false
    private var parkHandler: (@Sendable () -> Void)?

    var onPark: (@Sendable () -> Void)? {
        get { lock.withLock { parkHandler } }
        set { lock.withLock { parkHandler = newValue } }
    }

    func next() -> String {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        if call == 1 {
            onPark?()
            gate.wait()
        }
        return String(format: "00000000-0000-4000-8000-%012d", call)
    }

    func release() {
        let first = lock.withLock {
            defer { released = true }
            return !released
        }
        if first {
            gate.signal()
        }
    }
}
