import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Records the chunks an `EnvelopeProcessor` handed it (a stand-in for the importer where only the gate is under test).
final class ChunkSpy: SnapshotChunkHandling, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [IncomingSnapshotChunk] = []

    func receive(_ chunk: IncomingSnapshotChunk) async {
        lock.withLock { received.append(chunk) }
    }

    var chunks: [IncomingSnapshotChunk] {
        lock.withLock { received }
    }
}

/// MSGR-32.13-IOS AC1 / AC2 over the PRODUCTION path, with both ends real: the linked iPad's `sendSnapshotRequest` ->
/// the phone's `EnvelopeProcessor` + `LinkedStateSnapshotCoordinator` (the 7.4 producer, unchanged) -> the iPad's
/// `EnvelopeProcessor` (own aci + identity binding, primary-only gate) -> `LinkedStateImporter` -> the encrypted store.
final class LinkedStateImportFlowTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Rig {
        let account: LinkedStateAccount
        let store: LinkedStateImportStore
        let progress: InitialStateProgressFeed
    }

    /// The account with the importer installed on the iPad's processor and the phone's bundle served for device 1.
    private func rig() async throws -> Rig {
        let account = try await LinkedStateAccount.makeAskingForState(in: XCTUnwrap(directory))
        let progress = InitialStateProgressFeed()
        let store = LinkedStateImportStore(database: account.linked.database)
        await account.linked.processor.setSnapshotChunkHandler(LinkedStateImporter(store: store, progress: progress))
        return Rig(account: account, store: store, progress: progress)
    }

    /// The iPad asks; the phone answers from its stores; returns the batches the phone sent.
    private func requestAndAnswer(
        _ rig: Rig,
        timestamp: Int64 = 1_800_000_900_000
    ) async throws -> [OutgoingMessageBatch] {
        let account = rig.account
        try await account.linked.sender.sendSnapshotRequest(timestamp: timestamp)
        let batch = try XCTUnwrap(account.linked.batches(to: account.phone.aci).last)
        let outcome = try await account.process(MessagingFixture.envelope(batch, from: account.linked, toDevice: 1))
        XCTAssertEqual(outcome, .applied(.ignored))
        return try account.chunkBatches()
    }

    // MARK: - The request

    func testTheRequestIsOneSyncBatchToTheOwnAciAddressedToTheMobileOnly() async throws {
        let rig = try await rig()
        _ = try await requestAndAnswer(rig)

        let requests = rig.account.linked.server.requests(rig.account.linked.putMessages(to: rig.account.phone.aci))
        XCTAssertEqual(requests.count, 1, "exactly one own-aci PUT")
        let batch = try XCTUnwrap(rig.account.linked.batches(to: rig.account.phone.aci).first)
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [1], "the request goes to device 1 only")
        XCTAssertEqual(batch.messages.map(\.type), ["sync"])
        XCTAssertEqual(rig.account.outcomes.all.count, 1, "the phone answered the request")
    }

    // MARK: - The whole path

    func testTheIPadImportsExactlyWhatThePhoneHolds() async throws {
        let rig = try await rig()
        let batches = try await requestAndAnswer(rig)
        XCTAssertFalse(try rig.store.isInitialSyncComplete())

        for batch in batches {
            let outcome = try await rig.account.linked.processor.process(
                MessagingFixture.envelope(batch, from: rig.account.phone, toDevice: 2)
            )
            XCTAssertEqual(outcome, .applied(.ignored), "a chunk is recorded, never a message row")
        }

        XCTAssertTrue(try rig.store.isInitialSyncComplete())
        let phone = try LinkedStateSnapshot(LinkedStateInventoryStore(database: rig.account.phone.database).read())
        let ipad = try LinkedStateSnapshot(LinkedStateInventoryStore(database: rig.account.linked.database).read())
        XCTAssertEqual(ipad.encoded(), phone.encoded(), "the iPad's state is what the phone's snapshot described")
        XCTAssertEqual(
            try ProtocolFixture.rows(rig.account.linked.database, "SELECT count(*) FROM messages"), 0,
            "history is never part of the initial state"
        )
        let seen = await latestProgress(rig)
        XCTAssertEqual(seen, .completed)
    }

    private func latestProgress(_ rig: Rig) async -> InitialStateProgress? {
        rig.progress.latest
    }

    // MARK: - Primary-only (R3)

    func testAChunkFromAnotherLinkedDeviceIsRecordedAndNeverHandedOn() async throws {
        let rig = try await rig()
        let account = rig.account
        let third = try MessagingFixture.party(
            "linked-3", in: XCTUnwrap(directory), aci: account.phone.aci, deviceId: 3,
            identity: account.phone.party.identity
        )
        let spy = ChunkSpy()
        await account.linked.processor.setSnapshotChunkHandler(spy)
        let linkedUpload = try await MessagingFixture.publish(account.linked)
        try third.server.on(
            "GET /v1/keys/\(account.phone.aci)/*",
            MessagingFixture.bundle(linkedUpload, [
                MessagingFixture.device(linkedUpload, deviceId: 2, registrationId: account.linked.registrationId),
            ])
        )
        third.server.on(third.putMessages(to: account.phone.aci), ProtocolFixture.accepted)
        let chunk = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 5, snapshotId: LinkedStateImporterOrderTests.responseA, index: 0, total: 1,
            data: LinkedInitialStateDecoderTests.vectorSnapshot()
        ))
        try await third.sender.submit(
            encoded: ContentDocument.snapshotChunk(chunk).encoded(), timestamp: 5, to: account.phone.aci,
            envelopeType: "sync"
        )

        let outcome = try await account.linked.processor.process(
            MessagingFixture.envelope(XCTUnwrap(third.batches(to: account.phone.aci).last), from: third, toDevice: 2)
        )

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(spy.chunks.isEmpty, "a device-3 chunk reached the importer")
    }

    func testTheHandlerIsHonouredOnALinkedDeviceForDevice1ButNeverOnThePhone() async throws {
        let rig = try await rig()
        let account = rig.account
        let phoneSpy = ChunkSpy()
        let padSpy = ChunkSpy()
        await account.phone.processor.setSnapshotChunkHandler(phoneSpy)
        await account.linked.processor.setSnapshotChunkHandler(padSpy)
        let batches = try await requestAndAnswer(rig)
        for batch in batches {
            _ = try await account.linked.processor.process(
                MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
            )
        }
        XCTAssertEqual(padSpy.chunks.count, batches.count, "the primary's chunks reach a linked device")

        // The phone never imports: a chunk (from the iPad) is recorded only, handler installed or not.
        let chunk = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 6, snapshotId: LinkedStateImporterOrderTests.responseB, index: 0, total: 1, data: Data("x".utf8)
        ))
        try await account.linked.sender.submit(
            encoded: ContentDocument.snapshotChunk(chunk).encoded(), timestamp: 6, to: account.phone.aci,
            envelopeType: "sync"
        )
        let toPhone = try XCTUnwrap(account.linked.batches(to: account.phone.aci).last)
        _ = try await account.phone.processor.process(MessagingFixture.envelope(toPhone, from: account.linked))
        XCTAssertTrue(phoneSpy.chunks.isEmpty, "the phone handed a chunk to an importer")
    }

    func testAChunkOutsideASyncEnvelopeIsNeverHandedOn() async throws {
        let rig = try await rig()
        let account = rig.account
        let spy = ChunkSpy()
        await account.linked.processor.setSnapshotChunkHandler(spy)
        let batches = try await requestAndAnswer(rig)
        // The phone's real chunk ciphertext (a PreKeySignalMessage), but delivered as an ordinary `prekey` envelope.
        let real = try MessagingFixture.envelope(XCTUnwrap(batches.first), from: account.phone, toDevice: 2)
        let retyped = IncomingEnvelope(
            guid: real.guid, type: "prekey", sourceAci: real.sourceAci, sourceDeviceId: real.sourceDeviceId,
            timestamp: real.timestamp, content: real.content
        )

        _ = try await account.linked.processor.process(retyped)

        XCTAssertTrue(spy.chunks.isEmpty, "a chunk in a prekey envelope reached the importer")
        XCTAssertFalse(try rig.store.isInitialSyncComplete())
    }

    // MARK: - Decrypt failure (a distinct class)

    func testATamperedChunkIsRecordedAndAckedAndNothingIsImported() async throws {
        let rig = try await rig()
        let batches = try await requestAndAnswer(rig)
        let spy = ChunkSpy()
        await rig.account.linked.processor.setSnapshotChunkHandler(spy)
        let batch = try XCTUnwrap(batches.first)
        var envelope = try MessagingFixture.envelope(batch, from: rig.account.phone, toDevice: 2)
        var bytes = envelope.content
        bytes[bytes.count - 1] ^= 0xFF
        envelope = IncomingEnvelope(
            guid: envelope.guid, type: envelope.type, sourceAci: envelope.sourceAci,
            sourceDeviceId: envelope.sourceDeviceId, timestamp: envelope.timestamp, content: bytes
        )

        let outcome = try await rig.account.linked.processor.process(envelope)

        guard case .applied = outcome else { return XCTFail("a tampered chunk was not recorded: \(outcome)") }
        XCTAssertTrue(spy.chunks.isEmpty, "the importer saw a chunk that did not decrypt")
        XCTAssertFalse(try rig.store.isInitialSyncComplete())
        let duplicate = try await rig.account.linked.processor.process(envelope)
        XCTAssertEqual(duplicate, .duplicate, "the poisoned envelope was not recorded, so it would be redelivered")
    }
}
