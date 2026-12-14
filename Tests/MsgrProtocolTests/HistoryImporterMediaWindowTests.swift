import Foundation
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC1 (only media within the 45 days): the window is applied on the MESSAGE's timestamp at the
/// millisecond, an out-of-window part is never downloaded (its text still imports), and this iPad's own link-start
/// floor overrides a phone cutoff that reaches further back.
final class HistoryImporterMediaWindowTests: XCTestCase {
    private typealias Fixture = HistoryImportFixture
    private var environment: HistoryImportEnvironment?

    override func setUpWithError() throws {
        environment = try HistoryImportEnvironment()
    }

    override func tearDown() {
        environment?.cleanup()
    }

    private func run(
        _ archive: HistoryImportFixture.Archive,
        fetcher: SpyHistoryFetcher
    ) async throws -> (HistoryImportOutcome, OneTimeArchiveKey) {
        let environment = try XCTUnwrap(environment)
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
        let outcome = await environment.importer(fetcher).run(archive.decision, key: key)
        return (outcome, key)
    }

    func testTheCutoffMillisecondIsInAndOneMillisecondEarlierIsOutAndNeverDownloaded() async throws {
        let environment = try XCTUnwrap(environment)
        let cutoff = HistoryTransferRules.mediaCutoff(linkSessionStart: Fixture.createdAt)
        let manifest = Fixture.manifest(
            messages: [
                Fixture.mediaMessage("in", at: cutoff),
                Fixture.mediaMessage("out1", at: cutoff - 1),
                Fixture.mediaMessage("out2", at: cutoff - 10 * Fixture.day),
            ],
            media: [
                Fixture.mediaEntry(part: 1, message: "in"),
                Fixture.mediaEntry(part: 2, message: "out1"),
                Fixture.mediaEntry(part: 3, message: "out2"),
            ]
        )
        let archive = try Fixture.archive(manifest, plaintexts: [1: Data("in-window".utf8)])
        let fetcher = SpyHistoryFetcher(archive.parts)

        let (outcome, key) = try await run(archive, fetcher: fetcher)

        XCTAssertEqual(outcome, .imported(messages: 3, media: 1), "all text, one in-window file")
        XCTAssertTrue(key.isWiped)
        XCTAssertEqual(
            Set(fetcher.requested),
            [Fixture.indexId, Fixture.partId(0), Fixture.partId(1)],
            "the out-of-window parts (2 and 3) were never downloaded"
        )
        XCTAssertEqual(try environment.count("SELECT count(*) FROM attachments"), 1)
        XCTAssertEqual(environment.sealedFiles().count, 1, "exactly the in-window file is stored")
        let attached = try environment.count("""
        SELECT count(*) FROM attachments a JOIN messages m ON m.id = a.message_id WHERE m.timestamp = \(cutoff)
        """)
        XCTAssertEqual(attached, 1)
        XCTAssertEqual(
            try environment.body(ofMessageAt: cutoff - 1), "text of out1", "an out-of-window message keeps its text"
        )
    }

    func testThisIPadsOwnLinkStartFloorOverridesAnEarlierPhoneCutoff() async throws {
        let environment = try XCTUnwrap(environment)
        // The phone claims 100 days; this iPad's floor is linkStartedAt - 45 days - 1 hour.
        let manifest = Fixture.manifest(
            messages: [
                Fixture.mediaMessage("near", at: Fixture.createdAt - 44 * Fixture.day),
                Fixture.mediaMessage("far", at: Fixture.createdAt - 50 * Fixture.day),
            ],
            media: [Fixture.mediaEntry(part: 1, message: "near"), Fixture.mediaEntry(part: 2, message: "far")],
            mediaCutoff: Fixture.createdAt - 100 * Fixture.day
        )
        let archive = try Fixture.archive(manifest)
        let fetcher = SpyHistoryFetcher(archive.parts)

        let (outcome, _) = try await run(archive, fetcher: fetcher)

        XCTAssertEqual(outcome, .imported(messages: 2, media: 1))
        XCTAssertFalse(fetcher.requested.contains(Fixture.partId(2)), "the 50-day-old file is below this iPad's floor")
        XCTAssertEqual(try environment.count("SELECT count(*) FROM attachments"), 1)
    }

    func testTheFloorHasAnHourOfSkewAllowance() {
        let linkStart: Int64 = 1_800_000_000_000
        let floor = linkStart - HistoryTransferRules.mediaWindowMilliseconds - 3_600_000
        XCTAssertEqual(HistoryImportValidation.effectiveCutoff(manifestCutoff: 0, linkStartedAt: linkStart), floor)
        XCTAssertEqual(
            HistoryImportValidation.effectiveCutoff(manifestCutoff: floor + 5, linkStartedAt: linkStart), floor + 5,
            "a later phone cutoff wins"
        )
    }
}
