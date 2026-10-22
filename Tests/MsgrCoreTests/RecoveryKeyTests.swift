import Foundation
import MsgrCore
import XCTest

/// MSGR-9.3-IOS AC1: the recovery key of the secure-backup contract (docs/secure-backups.md).
final class RecoveryKeyTests: XCTestCase {
    /// The contract vector: bytes 0x00…0x27.
    private static let vectorBytes = Data((0 ..< 40).map { UInt8($0) })
    private static let vectorGrouped =
        "aaas ea2e awda qcaj bifs 2diq b6ib cesv cskt nf22 depb yha7 d2ru aijc enuc kjth"

    func testTheAlphabetIs32DistinctCharactersWithoutLookalikes() {
        XCTAssertEqual(RecoveryKey.alphabet.count, 32)
        XCTAssertEqual(Set(RecoveryKey.alphabet).count, 32)
        for lookalike: Character in ["l", "o", "0", "1"] {
            XCTAssertFalse(RecoveryKey.alphabet.contains(lookalike))
        }
    }

    func testAGeneratedKeyIs64AlphabetCharactersIn16GroupsOf4() throws {
        let key = try RecoveryKey.generate()
        XCTAssertEqual(key.value.count, 40)
        XCTAssertEqual(key.encoded.count, 64)
        XCTAssertTrue(key.encoded.allSatisfy { RecoveryKey.alphabet.contains($0) })
        XCTAssertEqual(key.groups.count, 16)
        XCTAssertTrue(key.groups.allSatisfy { $0.count == 4 })
        XCTAssertEqual(key.groups.joined(), key.encoded)
    }

    func testTwoGenerationsDiffer() throws {
        let first = try RecoveryKey.generate()
        let second = try RecoveryKey.generate()
        XCTAssertNotEqual(first.value, second.value)
        XCTAssertNotEqual(first.encoded, second.encoded)
    }

    func testTheVectorEncodesToTheDocumentedGroups() throws {
        let key = try XCTUnwrap(RecoveryKey(bytes: Self.vectorBytes))
        XCTAssertEqual(key.grouped, Self.vectorGrouped)
        XCTAssertEqual(key.encoded, Self.vectorGrouped.replacingOccurrences(of: " ", with: ""))
    }

    func testTheGroupedFormTypedInUppercaseWithStraySpacesParsesToTheSameKey() throws {
        let generated = try RecoveryKey.generate()
        let typed = "  " + generated.groups.map { $0.uppercased() }.joined(separator: "   ") + " \n"
        XCTAssertEqual(RecoveryKey(typed), generated)
        XCTAssertEqual(RecoveryKey(typed)?.value, generated.value)

        let vector = try XCTUnwrap(RecoveryKey(" " + Self.vectorGrouped.uppercased().replacingOccurrences(
            of: " ",
            with: "  "
        )))
        XCTAssertEqual(vector.value, Self.vectorBytes)
    }

    func testAnythingButExactly64AlphabetCharactersIsRefused() {
        let valid = Self.vectorGrouped.replacingOccurrences(of: " ", with: "")
        XCTAssertNotNil(RecoveryKey(valid))
        XCTAssertNil(RecoveryKey(String(valid.dropLast())), "63 characters")
        XCTAssertNil(RecoveryKey(valid + "a"), "65 characters")
        XCTAssertNil(RecoveryKey(""))
        for lookalike in ["l", "o", "0", "1", "-", "é"] {
            XCTAssertNil(RecoveryKey(lookalike + valid.dropFirst()), lookalike)
        }
        XCTAssertNil(RecoveryKey(bytes: Data(count: 39)))
        XCTAssertNil(RecoveryKey(bytes: Data(count: 41)))
    }

    func testAGroupMatchesCaseInsensitivelyAndOnlyAtItsIndex() throws {
        let key = try XCTUnwrap(RecoveryKey(bytes: Self.vectorBytes))
        XCTAssertTrue(key.matches(group: 0, typed: "AAAS"))
        XCTAssertTrue(key.matches(group: 15, typed: " kj th "))
        XCTAssertFalse(key.matches(group: 1, typed: "aaas"))
        XCTAssertFalse(key.matches(group: 0, typed: "aaa"))
        XCTAssertFalse(key.matches(group: 16, typed: "aaas"))
        XCTAssertFalse(key.matches(group: -1, typed: "aaas"))
    }

    func testAFailingRandomSourceThrowsAndNeverMakesAShortKey() {
        XCTAssertThrowsError(try RecoveryKey.generate(random: { _ in throw CancellationError() })) {
            XCTAssertEqual($0 as? RecoveryKey.GenerationError, .randomUnavailable)
        }
        XCTAssertThrowsError(try RecoveryKey.generate(random: { _ in Data(count: 39) }))
    }

    func testTheDescriptionNeverCarriesTheKey() throws {
        let key = try XCTUnwrap(RecoveryKey(bytes: Self.vectorBytes))
        for rendered in [key.description, key.debugDescription, String(describing: key), "\(key)"] {
            XCTAssertFalse(rendered.contains("aaas"), rendered)
            XCTAssertTrue(rendered.contains("redacted"), rendered)
        }
    }

    func testBackupStateNamesAreHonestAndCarryNoTimestamp() {
        XCTAssertEqual(BackupState.off.displayName, "Off")
        XCTAssertEqual(BackupState.pendingFirstBackup.displayName, "Pending first backup")
        XCTAssertEqual(BackupState.on.displayName, "On")
        XCTAssertEqual(BackupTier.free.rawValue, "free")
        XCTAssertEqual(BackupTier.paid.rawValue, "paid")
    }
}
