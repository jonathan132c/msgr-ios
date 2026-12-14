import Foundation
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC1 (a corrupt archive imports nothing): every refusal is its own DISTINCT outcome — a download that
/// failed, bytes whose SHA-256 is wrong, a digest-correct part whose AEAD fails, a document that contradicts the
/// decision, an expired decision — and each leaves no message, no attachment row, no marker, no sealed file and no
/// downloaded ciphertext behind, with the archive key wiped.
final class HistoryImporterCorruptionTests: XCTestCase {
    private typealias Fixture = HistoryImportFixture
    private var environment: HistoryImportEnvironment?

    override func setUpWithError() throws {
        environment = try HistoryImportEnvironment()
    }

    override func tearDown() {
        environment?.cleanup()
    }

    /// Runs `archive` and asserts nothing was kept; returns the outcome.
    @discardableResult
    private func importNothing(
        _ archive: HistoryImportFixture.Archive,
        fetcher: SpyHistoryFetcher? = nil,
        now: Int64 = HistoryImportFixture.createdAt + 1000,
        line: UInt = #line
    ) async throws -> HistoryImportOutcome {
        let environment = try XCTUnwrap(environment)
        let spy = fetcher ?? SpyHistoryFetcher(archive.parts)
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)
        let outcome = await environment.importer(spy, now: { now }).run(archive.decision, key: key)
        XCTAssertTrue(key.isWiped, "the key is wiped on every exit", line: line)
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages"), 0, line: line)
        XCTAssertEqual(try environment.count("SELECT count(*) FROM attachments"), 0, line: line)
        XCTAssertEqual(try environment.count("SELECT count(*) FROM conversations WHERE id = 'c1'"), 0, line: line)
        XCTAssertEqual(
            try environment.count("SELECT count(*) FROM account_state_versions WHERE key = 'history-import'"), 0,
            line: line
        )
        XCTAssertTrue(environment.sealedFiles().isEmpty, "no ingested file survives", line: line)
        for url in spy.downloadedFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "a downloaded file survives", line: line)
        }
        return outcome
    }

    func testADownloadThatFailsIsDownloadFailedNotAnIntegrityOutcome() async throws {
        let archive = try Fixture.archive(Fixture.manifest())
        let noIndex = SpyHistoryFetcher(archive.parts)
        noIndex.fail(Fixture.indexId)
        let outcomeIndex = try await importNothing(archive, fetcher: noIndex)
        XCTAssertEqual(outcomeIndex, .downloadFailed)

        let noManifest = SpyHistoryFetcher(archive.parts)
        noManifest.fail(Fixture.partId(0))
        let outcomeManifest = try await importNothing(archive, fetcher: noManifest)
        XCTAssertEqual(outcomeManifest, .downloadFailed)
    }

    func testBytesWithAWrongDigestAreADigestMismatchAndNothingIsDecrypted() async throws {
        let manifestFlipped = try Fixture.archive(Fixture.manifest(), tamper: .flipWithoutDigest(0))
        let outcomeManifest = try await importNothing(manifestFlipped)
        XCTAssertEqual(outcomeManifest, .digestMismatch)

        let mediaFlipped = try Fixture.archive(Fixture.manifest(), tamper: .flipWithoutDigest(1))
        let outcomeMedia = try await importNothing(mediaFlipped)
        XCTAssertEqual(outcomeMedia, .digestMismatch)
    }

    func testAPartWhoseDigestMatchesButWhoseAEADFailsIsDecryptFailed() async throws {
        let manifestTampered = try Fixture.archive(Fixture.manifest(), tamper: .flipWithDigest(0))
        let outcomeManifest = try await importNothing(manifestTampered)
        XCTAssertEqual(outcomeManifest, .decryptFailed, "tampering is not a transport failure")

        let mediaTampered = try Fixture.archive(Fixture.manifest(), tamper: .flipWithDigest(1))
        let outcomeMedia = try await importNothing(mediaTampered)
        XCTAssertEqual(outcomeMedia, .decryptFailed)
    }

    /// An earlier media file was already re-sealed into the store when a later part failed: it is deleted again.
    func testAFailureAfterAnEarlierFileWasIngestedDeletesIt() async throws {
        let manifest = Fixture.manifest(
            messages: [
                Fixture.mediaMessage("a", at: Fixture.createdAt - Fixture.day),
                Fixture.mediaMessage("b", at: Fixture.createdAt - 2 * Fixture.day),
            ],
            media: [Fixture.mediaEntry(part: 1, message: "a"), Fixture.mediaEntry(part: 2, message: "b")]
        )
        let archive = try Fixture.archive(manifest, tamper: .flipWithoutDigest(2))
        let fetcher = SpyHistoryFetcher(archive.parts)

        let outcome = try await importNothing(archive, fetcher: fetcher)

        XCTAssertEqual(outcome, .digestMismatch)
        XCTAssertTrue(fetcher.requested.contains(Fixture.partId(1)), "part 1 was ingested before part 2 failed")
    }

    func testADocumentThatContradictsTheDecisionIsMalformed() async throws {
        let wrongAci = Fixture.manifest(manifestAci: "00000000-0000-4000-8000-000000000009")
        let wrongDevice = Fixture.manifest(deviceId: 3)
        let badDirection = Fixture.manifest(messages: [
            .init(id: "m1", conversationId: "c1", timestamp: 1, direction: "sideways", senderAci: nil, body: "x"),
        ], media: [])
        let unknownConversation = Fixture.manifest(messages: [
            .init(id: "m1", conversationId: "nope", timestamp: 1, direction: "incoming", senderAci: nil, body: "x"),
        ], media: [])
        let duplicateIds = Fixture.manifest(messages: [
            .init(id: "m1", conversationId: "c1", timestamp: 1, direction: "incoming", senderAci: nil, body: "x"),
            .init(id: "m1", conversationId: "c1", timestamp: 2, direction: "incoming", senderAci: nil, body: "y"),
        ], media: [])
        let mediaOfNoMessage = Fixture.manifest(media: [Fixture.mediaEntry(part: 1, message: "ghost")])
        let badKind = Fixture.manifest(conversations: [.init(id: "c1", kind: "channel", title: nil, peerAci: nil)])
        let broken = [
            wrongAci, wrongDevice, badDirection, unknownConversation, duplicateIds, mediaOfNoMessage, badKind,
        ]
        for manifest in broken {
            let outcome = try await importNothing(Fixture.archive(manifest))
            XCTAssertEqual(outcome, .malformed)
        }
    }

    func testAnArchiveIdThatIsNotTheDecisionsIsMalformed() async throws {
        let archive = try Fixture.archive(Fixture.manifest())
        let other = HistoryImportDecision(
            binding: archive.decision.binding, archiveId: "00000000-0000-4000-8000-0000000000ff",
            indexAttachmentId: archive.decision.indexAttachmentId, indexDigest: archive.decision.indexDigest,
            expiresAt: archive.decision.expiresAt
        )
        let environment = try XCTUnwrap(environment)
        let key = OneTimeArchiveKey(copying: Fixture.archiveKey)

        let outcome = await environment.importer(SpyHistoryFetcher(archive.parts), now: { Fixture.createdAt })
            .run(other, key: key)

        XCTAssertEqual(outcome, .malformed)
        XCTAssertTrue(key.isWiped)
    }

    func testAnIndexLargerThanTheCapIsMalformedNotLoadedIntoMemory() async throws {
        var archive = try Fixture.archive(Fixture.manifest())
        archive = Fixture.Archive(
            decision: archive.decision,
            parts: archive.parts.merging([Fixture.indexId: Data(count: HistoryImportValidation.maxDocumentBytes + 1)]) {
                $1
            },
            manifest: archive.manifest
        )
        let outcome = try await importNothing(archive)
        XCTAssertEqual(outcome, .malformed)
    }

    func testAnExpiredDecisionIsExpiredWithZeroFetches() async throws {
        let archive = try Fixture.archive(Fixture.manifest())
        let fetcher = SpyHistoryFetcher(archive.parts)

        let atExpiry = try await importNothing(archive, fetcher: fetcher, now: archive.decision.expiresAt)

        XCTAssertEqual(atExpiry, .expired, "now == expiresAt is expired")
        XCTAssertTrue(fetcher.requested.isEmpty, "expiry is checked BEFORE any download")
    }

    func testTheInitialStateMustHaveLandedAndAnImportRunsAtMostOnce() async throws {
        let archive = try Fixture.archive(Fixture.manifest())
        let early = try HistoryImportEnvironment(initialState: false)
        defer { early.cleanup() }
        let earlyKey = OneTimeArchiveKey(copying: Fixture.archiveKey)

        let missing = await early.importer(SpyHistoryFetcher(archive.parts)).run(archive.decision, key: earlyKey)

        XCTAssertEqual(missing, .initialStateMissing)
        XCTAssertEqual(try early.count("SELECT count(*) FROM messages"), 0)
        XCTAssertTrue(early.sealedFiles().isEmpty, "the file ingested before the store refused is deleted")

        let environment = try XCTUnwrap(environment)
        let first = await environment.importer(SpyHistoryFetcher(archive.parts))
            .run(archive.decision, key: OneTimeArchiveKey(copying: Fixture.archiveKey))
        XCTAssertEqual(first, .imported(messages: 2, media: 1))
        let files = environment.sealedFiles()
        let second = await environment.importer(SpyHistoryFetcher(archive.parts))
            .run(archive.decision, key: OneTimeArchiveKey(copying: Fixture.archiveKey))
        XCTAssertEqual(second, .alreadyImported)
        XCTAssertEqual(environment.sealedFiles(), files, "the second run's ingested file is deleted again")
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages"), 2)
    }
}
