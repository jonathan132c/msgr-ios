import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-9.6-IOS: the committed Android-shape archive fixture (Tests/Fixtures/backup-archive-android-v1.bin + .jsonl).
/// Its plaintext is MSGR-9.2-ANDROID's archive-line vector of docs/secure-backups.md, verbatim (Android's field order,
/// a group, a quote, a pointer, a reaction and a pin), gzipped and sealed by the production `BackupArchive.seal` under
/// the vector archive key with the 0x55 × 12 nonce. The iOS-shape twin is backup-archive-v1.bin (MSGR-9.4-IOS).
///
/// Regenerating: delete both files and run this suite once; it writes them and fails, asking for a re-run.
final class BackupAndroidFixtureTests: XCTestCase {
    private static let binURL = BackupRestoreFixture.fixture("backup-archive-android-v1.bin")
    private static let linesURL = BackupRestoreFixture.fixture("backup-archive-android-v1.jsonl")

    func testTheAndroidFixtureIsTheDocVectorSealedByTheProductionSealer() throws {
        let vector = try BackupArchiveFixtureTests.androidVectorLines()
        let text = vector.joined(separator: "\n") + "\n"
        guard FileManager.default.fileExists(atPath: Self.binURL.path),
              FileManager.default.fileExists(atPath: Self.linesURL.path)
        else {
            try Data(text.utf8).write(to: Self.linesURL)
            try BackupArchive.seal(
                GzipStream.compress(Data(text.utf8)), key: BackupArchiveSeed.archiveKey, nonce: BackupArchiveSeed.nonce
            ).write(to: Self.binURL)
            return XCTFail("the Android fixture was missing and has been written; run the suite again")
        }
        XCTAssertEqual(try String(contentsOf: Self.linesURL, encoding: .utf8), text)
        let object = try Data(contentsOf: Self.binURL)
        XCTAssertEqual(object.prefix(12), BackupArchiveSeed.nonce)
        var seen: [String] = []
        let summary = try BackupReader(archiveKey: BackupArchiveSeed.archiveKey).read(objectAt: Self.binURL) {
            seen.append($0.line)
        }
        XCTAssertEqual(summary.tier, .free)
        XCTAssertEqual(seen, Array(vector.dropFirst()), "the Android lines must decode and re-encode byte for byte")
    }
}
