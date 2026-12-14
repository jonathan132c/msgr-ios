import Foundation
import GRDB
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.14-IOS AC2: no archive plaintext is written to a temporary file or any other disk path, imported content
/// lands only in the encrypted store, and the captured logs (proven able to see by their canary) carry no message
/// content, title, id or key — across a success, a corrupt archive, an expired decision and a failure mid-import.
final class HistoryImportPrivacyTests: XCTestCase {
    private typealias Fixture = HistoryImportFixture
    private var environment: HistoryImportEnvironment?

    override func setUpWithError() throws {
        environment = try HistoryImportEnvironment()
    }

    override func tearDown() {
        environment?.cleanup()
    }

    private var markers: [Data] {
        [
            Data(Fixture.bodyMarker.utf8), Data(Fixture.titleMarker.utf8), Data("MSGR3214-PLAINTEXT-MEDIA-".utf8),
            Fixture.mediaMarker.prefix(64),
        ]
    }

    private func contains(_ haystack: Data) -> Bool {
        markers.contains { haystack.range(of: $0) != nil }
    }

    private func files(under url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true
        }
    }

    private func temporaryEntries() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
    }

    private func mediaManifest() -> HistoryArchiveManifest {
        Fixture.manifest(
            messages: [
                Fixture.mediaMessage("a", at: Fixture.createdAt - Fixture.day),
                Fixture.mediaMessage("b", at: Fixture.createdAt - 2 * Fixture.day),
            ],
            media: [Fixture.mediaEntry(part: 1, message: "a"), Fixture.mediaEntry(part: 2, message: "b")]
        )
    }

    private func run(
        _ archive: HistoryImportFixture.Archive,
        fetcher: SpyHistoryFetcher,
        now: Int64 = HistoryImportFixture.createdAt + 1000
    ) async throws -> HistoryImportOutcome {
        let environment = try XCTUnwrap(environment)
        return await environment.importer(fetcher, now: { now })
            .run(archive.decision, key: OneTimeArchiveKey(copying: Fixture.archiveKey))
    }

    func testNoPlaintextReachesAnyDiskPathAndTheContentLivesOnlyInTheEncryptedStore() async throws {
        let environment = try XCTUnwrap(environment)
        let archive = try Fixture.archive(
            Fixture.manifest(), plaintexts: [1: Fixture.mediaMarker]
        )
        let fetcher = SpyHistoryFetcher(archive.parts)
        let before = temporaryEntries()

        let outcome = try await run(archive, fetcher: fetcher)

        XCTAssertEqual(outcome, .imported(messages: 2, media: 1))
        // Every ciphertext file the importer downloaded is gone, and nothing new under tmp/ carries a marker.
        XCTAssertFalse(fetcher.downloadedFiles.isEmpty)
        for url in fetcher.downloadedFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "downloaded ciphertext survives")
        }
        for name in temporaryEntries().subtracting(before) where !name.hasPrefix("LogCapture-") {
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
            for file in files(under: url) {
                if let data = try? Data(contentsOf: file) {
                    XCTAssertFalse(contains(data), "plaintext staged at \(name)")
                }
            }
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: environment.attachments.root.appendingPathComponent("tmp").path),
            "the attachment store's decrypted-temp directory was never used"
        )
        // The raw database (and any journal) and every sealed file hold no plaintext.
        let onDisk = files(under: environment.directory)
        XCTAssertFalse(onDisk.isEmpty)
        for file in onDisk {
            XCTAssertFalse(try contains(Data(contentsOf: file)), "plaintext in \(file.lastPathComponent)")
        }
        // The content IS in the encrypted store: the decrypting read returns it, the file on disk does not.
        let stored = try XCTUnwrap(environment.storedAttachment())
        XCTAssertEqual(try environment.attachments.read(stored.file), Fixture.mediaMarker)
        XCTAssertEqual(try environment.body(ofMessageAt: Fixture.createdAt - 5 * Fixture.day), Fixture.bodyMarker)
    }

    func testAFailureMidImportLeavesNoIngestedFileAndNoPlaintext() async throws {
        let environment = try XCTUnwrap(environment)
        let archive = try Fixture.archive(
            mediaManifest(), plaintexts: [1: Fixture.mediaMarker], tamper: .flipWithoutDigest(2)
        )
        let fetcher = SpyHistoryFetcher(archive.parts)

        let outcome = try await run(archive, fetcher: fetcher)

        XCTAssertEqual(outcome, .digestMismatch)
        XCTAssertTrue(fetcher.requested.contains(Fixture.partId(1)), "part 1 was ingested first")
        XCTAssertTrue(environment.sealedFiles().isEmpty, "the earlier ingested file is deleted again")
        for file in files(under: environment.directory) {
            XCTAssertFalse(try contains(Data(contentsOf: file)), "plaintext in \(file.lastPathComponent)")
        }
        for url in fetcher.downloadedFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testCapturedLogsCarryNoContentNameIdOrKeyOnAnyPath() async throws {
        let environment = try XCTUnwrap(environment)
        let good = try Fixture.archive(Fixture.manifest(), plaintexts: [1: Fixture.mediaMarker])
        let corrupt = try Fixture.archive(Fixture.manifest(), tamper: .flipWithDigest(0))
        let capture = try ProcessLogCapture()

        let success = try await run(good, fetcher: SpyHistoryFetcher(good.parts))
        let tampered = try await run(corrupt, fetcher: SpyHistoryFetcher(corrupt.parts))
        let expired = try await run(good, fetcher: SpyHistoryFetcher(good.parts), now: good.decision.expiresAt)
        let again = try await run(good, fetcher: SpyHistoryFetcher(good.parts))
        XCTAssertEqual(
            [success, tampered, expired, again],
            [.imported(messages: 2, media: 1), .decryptFailed, .expired, .alreadyImported]
        )

        let captured = try await capture.finish()

        let logged = captured.all
        var forbidden = [Fixture.bodyMarker, Fixture.titleMarker, "MSGR3214-PLAINTEXT-MEDIA-"]
        forbidden += [Fixture.peer, Fixture.archiveId, Fixture.indexId, Fixture.partId(0), Fixture.partId(1)]
        forbidden += [Fixture.archiveKey.base64EncodedString()]
        for text in forbidden {
            XCTAssertFalse(logged.contains(text), "\(text.prefix(12))… reached the captured logs")
        }
        // The outcomes themselves print as bare case names.
        for outcome in [success, tampered, expired, again] {
            let described = String(describing: outcome)
            XCTAssertFalse(described.contains(Fixture.bodyMarker))
            XCTAssertFalse(described.contains(Fixture.archiveId))
        }
        XCTAssertEqual(try environment.count("SELECT count(*) FROM messages"), 2)
    }
}
