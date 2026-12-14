import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC1 ("the archive key is wiped afterwards"): the importer owns a `OneTimeArchiveKey` it zeroes and
/// frees on EVERY exit — a successful import, each failure outcome, an expired decision and a cancelled run — and the
/// key object itself is redacted and unusable once wiped.
final class HistoryImporterKeyWipeTests: XCTestCase {
    private typealias Fixture = HistoryImportFixture
    private var environment: HistoryImportEnvironment?

    override func setUpWithError() throws {
        environment = try HistoryImportEnvironment()
    }

    override func tearDown() {
        environment?.cleanup()
    }

    func testTheKeyHoldsItsBytesUntilWipedThenNothing() {
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
        XCTAssertFalse(key.isWiped)
        XCTAssertEqual(key.withBytes { $0 }, Fixture.archiveKey)

        key.wipe()

        XCTAssertTrue(key.isWiped)
        XCTAssertNil(key.withBytes { $0 }, "a wiped key hands out nothing")
        key.wipe() // twice is safe
    }

    func testTheKeyIsRedactedInEveryPrintedForm() {
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
        XCTAssertEqual(String(describing: key), "OneTimeArchiveKey(<redacted>)")
        XCTAssertEqual(Mirror(reflecting: key).children.count, 0)
        var dumped = ""
        dump(key, to: &dumped)
        XCTAssertFalse(dumped.contains("buffer"))
    }

    /// One run of the importer: what it was given and the outcome it must end with.
    private struct WipeCase {
        let name: String
        let archive: HistoryImportFixture.Archive
        let now: Int64
        let expected: HistoryImportOutcome
    }

    func testEveryOutcomeWipesTheKey() async throws {
        let environment = try XCTUnwrap(environment)
        let good = try Fixture.archive(Fixture.manifest())
        let at = Fixture.createdAt
        let cases = try [
            WipeCase(name: "imported", archive: good, now: at + 1000, expected: .imported(messages: 2, media: 1)),
            WipeCase(name: "expired", archive: good, now: good.decision.expiresAt, expected: .expired),
            WipeCase(
                name: "digest", archive: Fixture.archive(Fixture.manifest(), tamper: .flipWithoutDigest(1)),
                now: at, expected: .digestMismatch
            ),
            WipeCase(
                name: "decrypt", archive: Fixture.archive(Fixture.manifest(), tamper: .flipWithDigest(0)),
                now: at, expected: .decryptFailed
            ),
            WipeCase(
                name: "malformed", archive: Fixture.archive(Fixture.manifest(deviceId: 9)), now: at,
                expected: .malformed
            ),
        ]
        for wipe in cases {
            let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
            let outcome = await environment.importer(SpyHistoryFetcher(wipe.archive.parts), now: { wipe.now })
                .run(wipe.archive.decision, key: key)
            XCTAssertEqual(outcome, wipe.expected, wipe.name)
            XCTAssertTrue(key.isWiped, "\(wipe.name): the key was not wiped")
        }
    }

    func testADownloadFailureWipesTheKey() async throws {
        let environment = try XCTUnwrap(environment)
        let archive = try Fixture.archive(Fixture.manifest())
        let fetcher = SpyHistoryFetcher(archive.parts)
        fetcher.fail(Fixture.indexId)
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)

        let outcome = await environment.importer(fetcher).run(archive.decision, key: key)

        XCTAssertEqual(outcome, .downloadFailed)
        XCTAssertTrue(key.isWiped)
    }

    private final class HangingFetcher: HistoryArchiveFetching, @unchecked Sendable {
        let started: XCTestExpectation

        init(_ started: XCTestExpectation) {
            self.started = started
        }

        func download(attachmentId _: String) async throws(HistoryFetchFailure) -> URL {
            started.fulfill()
            try? await Task.sleep(for: .seconds(3600))
            throw HistoryFetchFailure()
        }
    }

    func testACancelledRunWipesTheKey() async throws {
        let environment = try XCTUnwrap(environment)
        let archive = try Fixture.archive(Fixture.manifest())
        let started = expectation(description: "the importer reached its first download")
        let importer = environment.importer(HangingFetcher(started))
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
        let task = Task { await importer.run(archive.decision, key: key) }
        await fulfillment(of: [started], timeout: 30)

        task.cancel()
        let outcome = await task.value

        XCTAssertEqual(outcome, .downloadFailed)
        XCTAssertTrue(key.isWiped)
    }
}
