import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS AC2: the phone's REAL multi-chunk responses (a seeded store large enough for several 32 KiB chunks,
/// sent through the production path and opened with the peer's own session) converge under the published consumer
/// algorithm (`LinkedStateReassembler`) whatever the delivery does: out of order, replayed, interrupted, re-requested.
/// Two failure classes are kept apart: a chunk that never arrives (transport loss: no envelope, so nothing recorded —
/// the consumer re-requests) and a tampered one (its envelope fails decryption: recorded as processed, nothing
/// applied).
final class LinkedStateSnapshotConvergenceTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private typealias Chunk = ContentDocument.SnapshotChunk
    private let clock = TestClock()

    /// The seeded account plus enough discovered contacts that one response needs several chunks.
    private func largeAccount() async throws -> LinkedStateAccount {
        let account = try await LinkedStateAccount.make(
            in: XCTUnwrap(directory),
            clock: clock.clock,
            makeSnapshotId: { UUID().uuidString.lowercased() }
        )
        let extra = (0 ..< 1200).map { index in
            DiscoveredMatch(
                numberHash: Data("contact-hash-\(index)-padding-to-a-realistic-length".utf8).base64EncodedString(),
                aci: UUID().uuidString.lowercased()
            )
        }
        let store = DiscoveredContactStore(database: account.phone.database)
        try store.replaceMatches(
            LinkedStateFixture.aliceHashes.map { DiscoveredMatch(numberHash: $0, aci: LinkedStateFixture.alice) }
                + [DiscoveredMatch(numberHash: LinkedStateFixture.bobHash, aci: LinkedStateFixture.bob)] + extra,
            now: 2
        )
        account.phone.server.on(LinkedStateAccount.getDevices, LinkedStateAccount.devices([1, 2]))
        return account
    }

    /// One full response: the phone answers a fresh request; returns the chunks as device 2 opened them.
    private func respond(_ account: LinkedStateAccount, timestamp: Int64) async throws -> [Chunk] {
        let before = try account.chunkBatches().count
        _ = try await account.phone.processor.process(account.request(timestamp: timestamp))
        let batches = try Array(account.chunkBatches().dropFirst(before))
        return try batches.map { batch in
            guard case let .snapshotChunk(chunk) = try ContentDocument.decode(ContentPadding.unpad(account.open(batch)))
            else { throw LinkedStateAccount.NotAChunk() }
            return chunk
        }
    }

    private func expectedBytes(_ account: LinkedStateAccount) throws -> Data {
        try LinkedStateSnapshot(LinkedStateInventoryStore(database: account.phone.database).read()).encoded()
    }

    func testOutOfOrderAndReplayedChunksConvergeOnceWithNoDuplicateMergeKeys() async throws {
        let account = try await largeAccount()
        let chunks = try await respond(account, timestamp: 10)
        XCTAssertGreaterThanOrEqual(chunks.count, 3, "the seeded state spans several chunks")
        XCTAssertEqual(Set(chunks.map(\.snapshotId)).count, 1)
        XCTAssertEqual(chunks.map(\.index), Array(0 ..< chunks.count), "consecutive ranges in index order")
        XCTAssertTrue(chunks.allSatisfy { $0.total == chunks.count }, "every chunk carries the completion marker")

        var reassembler = LinkedStateReassembler()
        var imported = LinkedStateImport()
        let delivered = chunks.reversed() + chunks.shuffled() + chunks
        var completions: [LinkedStateSnapshot] = []
        for chunk in delivered {
            if let snapshot = reassembler.accept(chunk) {
                completions.append(snapshot)
                imported.apply(snapshot)
            }
        }

        XCTAssertEqual(completions.count, 1, "a replayed response completes once")
        XCTAssertEqual(completions.first?.encoded(), try expectedBytes(account))
        let snapshot = try XCTUnwrap(completions.first)
        XCTAssertEqual(imported.contacts.count, snapshot.contacts.count, "no duplicate contact")
        XCTAssertEqual(imported.groups.count, snapshot.groups.count, "no duplicate group")
        XCTAssertEqual(imported.conversations.count, snapshot.conversations.count, "no duplicate conversation")
        imported.apply(snapshot)
        XCTAssertEqual(imported.contacts.count, snapshot.contacts.count, "re-importing merges by key")
    }

    func testCompletionFiresExactlyWhenEveryIndexOfOneResponseIsPresent() async throws {
        let account = try await largeAccount()
        let chunks = try await respond(account, timestamp: 10)
        var reassembler = LinkedStateReassembler()

        for chunk in chunks.dropLast() {
            XCTAssertNil(reassembler.accept(chunk), "completed before index \(chunks.count - 1) arrived")
        }
        XCTAssertTrue(reassembler.isIncomplete)
        XCTAssertNotNil(try reassembler.accept(XCTUnwrap(chunks.last)))
        XCTAssertFalse(reassembler.isIncomplete)
    }

    /// Transport loss: a chunk's envelope never arrives. Nothing completes or applies; the re-request's FRESH response
    /// supersedes the stale partial one, and a late chunk of the stale response changes nothing.
    func testAnInterruptedTransferNeverAppliesAndAReRequestSupersedesIt() async throws {
        let account = try await largeAccount()
        let first = try await respond(account, timestamp: 10)
        clock.advance(seconds: 5)
        let second = try await respond(account, timestamp: 20)
        XCTAssertNotEqual(first.first?.snapshotId, second.first?.snapshotId, "a re-request gets a fresh snapshotId")

        var reassembler = LinkedStateReassembler()
        var imported = LinkedStateImport()
        let lost = first.count / 2
        for chunk in first where chunk.index != lost {
            XCTAssertNil(reassembler.accept(chunk))
        }
        XCTAssertTrue(reassembler.isIncomplete, "the interrupted response is pending, never complete")
        XCTAssertTrue(imported.contacts.isEmpty, "nothing of a partial response applied")

        var completed: LinkedStateSnapshot?
        for chunk in second {
            if let snapshot = reassembler.accept(chunk) {
                completed = snapshot
                imported.apply(snapshot)
            }
        }
        XCTAssertEqual(completed?.encoded(), try expectedBytes(account))
        XCTAssertNil(reassembler.accept(first[lost]), "the stale response's late chunk is ignored")
        XCTAssertEqual(reassembler.completed.count, 1)
    }

    /// Tampering: the same chunk, its ciphertext altered in transit, fails decryption on the linked device. Its
    /// production processor only records the guid (nothing applied, no row), and the response stays incomplete —
    /// unlike the lost chunk above, the envelope WAS delivered and is recorded as processed.
    func testATamperedChunkFailsDecryptionIsOnlyRecordedAndNeverApplied() async throws {
        let account = try await largeAccount()
        _ = try await account.phone.processor.process(account.request(timestamp: 10))
        let batches = try account.chunkBatches()
        XCTAssertGreaterThanOrEqual(batches.count, 3)
        let tamperedIndex = 1
        var tampered = try MessagingFixture.envelope(batches[tamperedIndex], from: account.phone, toDevice: 2)
        var bytes = [UInt8](tampered.content)
        bytes[bytes.count / 2] ^= 0xFF
        tampered = IncomingEnvelope(
            guid: tampered.guid, type: tampered.type, sourceAci: tampered.sourceAci,
            sourceDeviceId: tampered.sourceDeviceId, timestamp: tampered.timestamp, content: Data(bytes)
        )

        let outcome = try await account.linked.processor.process(tampered)

        XCTAssertEqual(outcome, .applied(.ignored), "a sync that does not decrypt is only recorded")
        XCTAssertEqual(try ProtocolFixture.rows(account.linked.database, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(
            try ProtocolFixture.rows(
                account.linked.database, "SELECT count(*) FROM processed_envelopes WHERE guid = ?", [tampered.guid]
            ),
            1,
            "a delivered-but-tampered chunk is recorded (a lost one never is)"
        )
        var reassembler = LinkedStateReassembler()
        for (index, batch) in batches.enumerated() where index != tamperedIndex {
            guard case let .snapshotChunk(chunk) = try ContentDocument.decode(ContentPadding.unpad(account.open(batch)))
            else { return XCTFail("batch \(index) did not open to a chunk") }
            XCTAssertNil(reassembler.accept(chunk))
        }
        XCTAssertTrue(reassembler.isIncomplete, "a response missing its tampered chunk never completes")
    }

    /// Bytes that do not form a v1 document (a forged response that is complete by index) complete nothing.
    func testACompleteResponseThatDoesNotDecodeAppliesNothing() throws {
        let id = UUID().uuidString.lowercased()
        let chunks = try XCTUnwrap(ContentDocument.snapshotChunks(
            of: Data(#"{"v":2}"#.utf8),
            snapshotId: id,
            timestamp: 1
        ))
        var reassembler = LinkedStateReassembler()
        XCTAssertNil(try reassembler.accept(XCTUnwrap(chunks.first)))
        XCTAssertTrue(reassembler.completed.isEmpty)
    }
}
