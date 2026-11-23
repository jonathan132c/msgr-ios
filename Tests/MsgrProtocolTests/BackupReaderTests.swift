import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-9.6-IOS AC1 / AC4: `BackupReader` verifies every chunk of a production-sealed archive, refuses the object at
/// the chunk that fails — the FIRST one for a wrong key — and refuses an invalid later record, a missing header or a
/// cancellation. Each clause is its own test; the object is mutated per test.
final class BackupReaderTests: XCTestCase {
    private func write(_ object: Data) throws -> URL {
        let url = try BackupRestoreFixture.directory(self).appendingPathComponent("object")
        try object.write(to: url)
        return url
    }

    private func read(
        _ object: Data,
        key: Data = BackupArchiveSeed.archiveKey,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> (Result<BackupArchiveSummary, BackupReadFailure>, [BackupArchiveRecord]) {
        let url = try write(object)
        var seen: [BackupArchiveRecord] = []
        let reader = BackupReader(archiveKey: key, isCancelled: isCancelled)
        do throws(BackupReadFailure) {
            let summary = try reader.read(objectAt: url) { seen.append($0) }
            return (.success(summary), seen)
        } catch {
            return (.failure(error), seen)
        }
    }

    private static let multiChunk: Data = {
        do {
            return try BackupRestoreFixture.seal(BackupRestoreFixture.multiChunkLines())
        } catch {
            preconditionFailure("the multi-chunk archive could not be sealed")
        }
    }()

    func testTheCommittedFixtureReadsBackToItsLines() throws {
        let object = try Data(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.bin"))
        let expected = try String(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let (result, seen) = try read(object)
        XCTAssertEqual(try result.get(), BackupArchiveSummary(
            createdAt: BackupArchiveSeed.createdAt, tier: .free, records: expected.count - 1
        ))
        XCTAssertEqual(seen.map(\.line), Array(expected.dropFirst()))
    }

    func testTheMultiChunkArchiveSpansAtLeastThreeChunksAndReadsCompletely() throws {
        XCTAssertGreaterThanOrEqual(BackupRestoreFixture.chunks(of: Self.multiChunk).count, 3)
        let (result, seen) = try read(Self.multiChunk)
        XCTAssertEqual(try result.get().records, BackupRestoreFixture.multiChunkMessages + 1)
        XCTAssertEqual(seen.count, BackupRestoreFixture.multiChunkMessages + 1)
    }

    func testABitFlippedInTheFirstChunkFailsThereBeforeAnyRecord() throws {
        var object = Self.multiChunk
        let first = BackupRestoreFixture.chunks(of: object)[0]
        object[first.offset + 100] ^= 0x01
        let (result, seen) = try read(object)
        XCTAssertEqual(result.failure, .wrongKey)
        XCTAssertTrue(seen.isEmpty, "nothing may be handed on from a chunk that did not verify")
    }

    func testABitFlippedInAMiddleChunkFailsAtThatChunk() throws {
        var object = Self.multiChunk
        let middle = BackupRestoreFixture.chunks(of: object)[1]
        object[middle.offset + middle.length / 2] ^= 0x40
        let (result, _) = try read(object)
        XCTAssertEqual(result.failure, .corrupted(chunk: 1))
    }

    func testABitFlippedInTheFinalChunkFailsAtTheFinalChunk() throws {
        var object = Self.multiChunk
        let chunks = BackupRestoreFixture.chunks(of: object)
        object[object.count - 1] ^= 0x80
        let (result, _) = try read(object)
        XCTAssertEqual(result.failure, .corrupted(chunk: UInt32(chunks.count - 1)))
    }

    func testADroppedFinalChunkFailsBecauseTheLastRemainingChunkWasNotSealedFinal() throws {
        let object = Self.multiChunk
        let chunks = BackupRestoreFixture.chunks(of: object)
        let truncated = object.prefix(chunks[chunks.count - 1].offset)
        let (result, _) = try read(Data(truncated))
        XCTAssertEqual(result.failure, .corrupted(chunk: UInt32(chunks.count - 2)))
    }

    func testADifferentRecoveryKeyFailsAtTheFirstChunk() throws {
        let other = try BackupKeys(recoveryKey: BackupRestoreFixture.otherKey)
        let object = try Data(contentsOf: BackupRestoreFixture.fixture("backup-archive-v1.bin"))
        let (result, seen) = try read(object, key: other.archiveKey)
        XCTAssertEqual(result.failure, .wrongKey)
        XCTAssertTrue(seen.isEmpty)
    }

    func testAnInvalidLaterRecordRefusesTheWholeArchive() throws {
        var lines = BackupRestoreFixture.multiChunkLines()
        lines.append(#"{"t":"pin","conversationId":"c1","targetTimestamp":"1","targetAuthorAci":"a"}"#)
        let (result, seen) = try read(BackupRestoreFixture.seal(lines))
        XCTAssertEqual(result.failure, .invalidArchive)
        XCTAssertEqual(
            seen.count, BackupRestoreFixture.multiChunkMessages + 1,
            "the valid records before it were only handed on to be staged"
        )
    }

    func testAnArchiveWithoutItsHeaderOrWithASecondHeaderIsInvalid() throws {
        let lines = BackupRestoreFixture.multiChunkLines()
        XCTAssertEqual(try read(BackupRestoreFixture.seal(Array(lines.dropFirst()))).0.failure, .invalidArchive)
        XCTAssertEqual(try read(BackupRestoreFixture.seal(lines + [lines[0]])).0.failure, .invalidArchive)
    }

    func testCancellationStopsTheRead() throws {
        let calls = Counter()
        let (result, _) = try read(Self.multiChunk) { calls.increment() > 1 }
        XCTAssertEqual(result.failure, .cancelled)
    }

    func testStreamingGunzipMatchesTheWholeBufferDecoderAtEverySplit() throws {
        let plaintext = Data(BackupRestoreFixture.multiChunkLines().prefix(200).joined(separator: "\n").utf8)
        let gzipped = try GzipStream.compress(plaintext)
        for split in [1, 7, 11, 4096, gzipped.count - 9, gzipped.count - 1] {
            let decoder = try GzipDecoder()
            var output = Data()
            let sink: (Data) -> Void = { output.append($0) }
            try decoder.write(gzipped.prefix(split), to: sink)
            try decoder.write(gzipped.dropFirst(split), to: sink)
            try decoder.finish(to: sink)
            XCTAssertEqual(output, plaintext, "split at \(split)")
        }
    }

    func testStreamingGunzipRefusesABadTrailerAndTrailingBytes() throws {
        var gzipped = try GzipStream.compress(Data("hello".utf8))
        let sink: (Data) -> Void = { _ in }
        var corrupt = gzipped
        corrupt[corrupt.count - 5] ^= 0xFF
        let bad = try GzipDecoder()
        try bad.write(corrupt, to: sink)
        XCTAssertThrowsError(try bad.finish(to: sink))
        gzipped.append(Data(repeating: 0, count: 8))
        let trailing = try GzipDecoder()
        XCTAssertThrowsError(try {
            try trailing.write(gzipped, to: sink)
            try trailing.finish(to: sink)
        }())
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

private extension Result {
    var failure: Failure? {
        if case let .failure(error) = self {
            return error
        }
        return nil
    }
}
