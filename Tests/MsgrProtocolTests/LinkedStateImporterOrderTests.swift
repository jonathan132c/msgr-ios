import Foundation
import GRDB
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.13-IOS AC1: whatever order the phone's chunks arrive in — shuffled, duplicated, interrupted by a re-request
/// — the PRODUCTION importer (reassembly -> strict decode -> one transaction) leaves each contact, group and
/// conversation exactly once plus the synced settings, and nothing before the last index. The published vector's
/// `snapshot` is re-cut into consecutive ranges (the contract permits any cut up to 32 KiB).
final class LinkedStateImporterOrderTests: XCTestCase {
    static let responseA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    static let responseB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    static let responseC = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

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
        let database: MsgrDatabase
        let importer: LinkedStateImporter
        let progress: InitialStateProgressFeed
        let store: LinkedStateImportStore
    }

    private func newRig(_ name: String = "ipad") throws -> Rig {
        let party = try ProtocolFixture.party(name: name, in: XCTUnwrap(directory))
        let progress = InitialStateProgressFeed()
        let store = LinkedStateImportStore(database: party.database)
        return Rig(
            database: party.database,
            importer: LinkedStateImporter(store: store, progress: progress),
            progress: progress,
            store: store
        )
    }

    static func cut(
        _ bytes: Data,
        parts: Int,
        id: String,
        timestamp: Int64,
        total: Int? = nil
    ) throws -> [ContentDocument.SnapshotChunk] {
        let size = (bytes.count + parts - 1) / parts
        return try (0 ..< parts).map { index in
            let start = index * size
            let end = min(start + size, bytes.count)
            return try XCTUnwrap(ContentDocument.SnapshotChunk(
                timestamp: timestamp, snapshotId: id, index: index, total: total ?? parts,
                data: Data(bytes[start ..< end])
            ))
        }
    }

    private func count(_ rig: Rig, _ sql: String) throws -> Int {
        try ProtocolFixture.rows(rig.database, sql)
    }

    private func assertImportedExactlyOnce(_ rig: Rig, line: UInt = #line) throws {
        XCTAssertEqual(try count(rig, "SELECT count(DISTINCT aci) FROM peer_profiles"), 2, "alice + cara", line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM discovered_contacts"), 3, line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM groups"), 1, line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM group_members"), 2, line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations"), 4, line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations WHERE id = 'note-to-self'"), 1, line: line)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations WHERE kind = 'direct'"), 2, line: line)
        XCTAssertEqual(
            try count(rig, "SELECT count(*) FROM account_state_versions WHERE key = 'initial-state'"), 1, line: line
        )
    }

    private func deliver(_ chunk: ContentDocument.SnapshotChunk, to rig: Rig) async {
        await rig.importer.receive(IncomingSnapshotChunk(chunk: chunk))
    }

    private func latest(_ rig: Rig) async -> InitialStateProgress? {
        rig.progress.latest
    }

    // MARK: - Shuffled

    func testEveryShuffledOrderImportsNothingUntilTheLastIndexThenEverythingOnce() async throws {
        let bytes = try LinkedInitialStateDecoderTests.vectorSnapshot()
        for (round, order) in [[4, 2, 0, 3, 1], [1, 3, 0, 4, 2], [2, 0, 4, 1, 3]].enumerated() {
            let rig = try newRig("shuffled-\(round)")
            let chunks = try Self.cut(bytes, parts: 5, id: Self.responseA, timestamp: 1_800_000_900_000)
            for (position, index) in order.enumerated() {
                await deliver(chunks[index], to: rig)
                if position < order.count - 1 {
                    let early = try count(rig, "SELECT count(*) FROM conversations")
                    XCTAssertEqual(early, 0, "applied early, order \(order)")
                    XCTAssertFalse(try rig.store.isInitialSyncComplete())
                }
            }
            XCTAssertTrue(try rig.store.isInitialSyncComplete(), "order \(order)")
            try assertImportedExactlyOnce(rig)
            let last = await latest(rig)
            XCTAssertEqual(last, .completed)
        }
    }

    func testTheSingleChunkTheProducerPublishedImportsAsIs() async throws {
        let rig = try newRig()
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let published = try XCTUnwrap((fixture["chunks"] as? [String])?.first)
        guard case let .snapshotChunk(chunk) = ContentDocument.decode(Data(published.utf8)) else {
            return XCTFail("the published chunk did not decode")
        }
        await deliver(chunk, to: rig)
        try assertImportedExactlyOnce(rig)
    }

    // MARK: - Duplicated

    func testDuplicatedChunksAndAReplayedResponseNeverImportTwice() async throws {
        let rig = try newRig()
        let chunks = try Self.cut(
            LinkedInitialStateDecoderTests.vectorSnapshot(), parts: 5, id: Self.responseA, timestamp: 1_800_000_900_000
        )
        for chunk in chunks {
            await deliver(chunk, to: rig)
            await deliver(chunk, to: rig)
        }
        try assertImportedExactlyOnce(rig)

        // Prove the replay is ignored, not merely idempotent: a row removed after completion stays removed.
        try await rig.database.queue.write { db in try db.execute(sql: "DELETE FROM discovered_contacts") }
        for chunk in chunks {
            await deliver(chunk, to: rig)
        }
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM discovered_contacts"), 0, "a replayed response re-imported")
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations"), 4)
    }

    // MARK: - Interrupted

    func testAnInterruptedResponseIsSupersededByTheReRequestAndLateChunksAreIgnored() async throws {
        let rig = try newRig()
        let bytes = try LinkedInitialStateDecoderTests.vectorSnapshot()
        let stale = try Self.cut(bytes, parts: 5, id: Self.responseA, timestamp: 1_800_000_900_000)
        let fresh = try Self.cut(bytes, parts: 5, id: Self.responseB, timestamp: 1_800_000_960_000)

        for index in [0, 1, 3, 4] { // response A misses index 2
            await deliver(stale[index], to: rig)
        }
        XCTAssertFalse(try rig.store.isInitialSyncComplete())
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations"), 0, "a partial response applied")
        let waiting = await latest(rig)
        XCTAssertEqual(waiting, .receiving(received: 4, total: 5))

        await deliver(fresh[0], to: rig) // the re-request's response supersedes A
        await deliver(stale[2], to: rig) // a late chunk of the superseded response
        XCTAssertFalse(try rig.store.isInitialSyncComplete(), "a late chunk of A completed something")
        for index in 1 ... 4 {
            await deliver(fresh[index], to: rig)
        }
        try assertImportedExactlyOnce(rig)
    }

    func testAnOlderResponseAndAMismatchedTotalAreIgnoredWhileANewerOneAssembles() async throws {
        let rig = try newRig()
        let bytes = try LinkedInitialStateDecoderTests.vectorSnapshot()
        let older = try Self.cut(bytes, parts: 5, id: Self.responseC, timestamp: 1_800_000_000_000)
        let newer = try Self.cut(bytes, parts: 5, id: Self.responseB, timestamp: 1_800_000_960_000)
        let wrongTotal = try Self.cut(bytes, parts: 6, id: Self.responseB, timestamp: 1_800_000_960_000)

        await deliver(newer[0], to: rig)
        for chunk in older { // a whole older response while B is assembling: ignored
            await deliver(chunk, to: rig)
        }
        XCTAssertFalse(try rig.store.isInitialSyncComplete(), "an older response completed")
        await deliver(wrongTotal[1], to: rig) // same id, other total: ignored
        for index in 1 ... 4 {
            await deliver(newer[index], to: rig)
        }
        try assertImportedExactlyOnce(rig)
    }

    func testTwoSequentialCompletedSnapshotsMergeByKeyAndTheLaterWins() async throws {
        let rig = try newRig()
        let first = try LinkedInitialStateDecoderTests.vectorSnapshot()
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: first) as? [String: Any])
        var conversations = try XCTUnwrap(document["conversations"] as? [[String: Any]])
        conversations[0]["title"] = "Alice L."
        conversations[0]["pinned"] = false
        document["conversations"] = conversations
        let second = try JSONSerialization.data(withJSONObject: document)

        for chunk in try Self.cut(first, parts: 3, id: Self.responseA, timestamp: 1_800_000_900_000) {
            await deliver(chunk, to: rig)
        }
        for chunk in try Self.cut(second, parts: 3, id: Self.responseB, timestamp: 1_800_000_960_000) {
            await deliver(chunk, to: rig)
        }

        try assertImportedExactlyOnce(rig)
        let later = try count(
            rig, "SELECT count(*) FROM conversations WHERE id = 'conv-alice' AND title = 'Alice L.' AND pinned = 0"
        )
        XCTAssertEqual(later, 1)
    }

    /// Rule 2 holds after completion too: once a newer response completed, a whole OLDER response that arrives late
    /// (nothing in progress any more) is ignored, so its state never overwrites the newer import.
    func testAnOlderResponseArrivingAfterANewerOneCompletedIsIgnored() async throws {
        let rig = try newRig()
        let older = try LinkedInitialStateDecoderTests.vectorSnapshot()
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: older) as? [String: Any])
        var conversations = try XCTUnwrap(document["conversations"] as? [[String: Any]])
        conversations[0]["title"] = "Alice L."
        document["conversations"] = conversations
        let newer = try JSONSerialization.data(withJSONObject: document)

        for chunk in try Self.cut(newer, parts: 3, id: Self.responseB, timestamp: 1_800_000_960_000) {
            await deliver(chunk, to: rig)
        }
        try assertImportedExactlyOnce(rig)
        for chunk in try Self.cut(older, parts: 3, id: Self.responseC, timestamp: 1_800_000_000_000) {
            await deliver(chunk, to: rig)
        }

        let kept = try count(rig, "SELECT count(*) FROM conversations WHERE id = 'conv-alice' AND title = 'Alice L.'")
        XCTAssertEqual(kept, 1, "an older response imported after a newer one completed")
    }

    // MARK: - Failure boundaries

    func testACompleteButMalformedResponseAppliesNothingAndWritesNoMarker() async throws {
        let rig = try newRig()
        let garbage = Data(#"{"v":1,"contacts":[],"groups":[],"conversations":[],"settings":{"unexpected":true}}"#.utf8)
        for chunk in try Self.cut(garbage, parts: 2, id: Self.responseA, timestamp: 1_800_000_900_000) {
            await deliver(chunk, to: rig)
        }

        let outcome = await latest(rig)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertFalse(try rig.store.isInitialSyncComplete(), "a rejected response left a completion marker")
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations"), 0)
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM discovered_contacts"), 0)
    }

    func testARejectedResponseDoesNotBlockTheNextOne() async throws {
        let rig = try newRig()
        let garbage = Data("{}".utf8)
        for chunk in try Self.cut(garbage, parts: 2, id: Self.responseA, timestamp: 1_800_000_900_000) {
            await deliver(chunk, to: rig)
        }
        for chunk in try Self.cut(
            LinkedInitialStateDecoderTests.vectorSnapshot(), parts: 4, id: Self.responseB, timestamp: 1_800_000_960_000
        ) {
            await deliver(chunk, to: rig)
        }
        try assertImportedExactlyOnce(rig)
    }

    func testAMissingChunkWritesNothingAndLeavesTheDeviceIncomplete() async throws {
        let rig = try newRig()
        let chunks = try Self.cut(
            LinkedInitialStateDecoderTests.vectorSnapshot(), parts: 5, id: Self.responseA, timestamp: 1_800_000_900_000
        )
        for index in [0, 1, 2, 3] {
            await deliver(chunks[index], to: rig)
        }
        XCTAssertFalse(try rig.store.isInitialSyncComplete())
        XCTAssertEqual(try count(rig, "SELECT count(*) FROM conversations"), 0)
        let outcome = await latest(rig)
        XCTAssertEqual(outcome, .receiving(received: 4, total: 5), "the request timer is left to chase the rest")
    }
}
