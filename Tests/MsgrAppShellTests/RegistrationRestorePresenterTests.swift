@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import XCTest

/// MSGR-9.6-IOS AC4: the wrong-key copy is exactly "That key doesn't open a backup" — for a first chunk that does not
/// open AND for a server that holds no backup for the key — and every other failure says something of its own.
final class RegistrationRestorePresenterTests: XCTestCase {
    private static let all: [BackupRestoreFailure] = [
        .wrongKey, .noBackupForKey, .noArchive, .downloadFailed, .corrupted, .invalidArchive, .storeUnavailable, .busy,
        .cancelled,
    ]

    func testAWrongKeySaysExactlyThatItDoesNotOpenABackup() {
        XCTAssertEqual(RegistrationRestorePresenter.message(.wrongKey), "That key doesn't open a backup")
        XCTAssertEqual(RegistrationRestorePresenter.message(.noBackupForKey), "That key doesn't open a backup")
    }

    func testEveryOtherFailureHasItsOwnCopy() {
        let others = Self.all.filter { $0 != .wrongKey && $0 != .noBackupForKey }
        for failure in others {
            let message = RegistrationRestorePresenter.message(failure)
            XCTAssertFalse(message.isEmpty, "\(failure)")
            XCTAssertNotEqual(message, RegistrationRestorePresenter.wrongKey, "\(failure) reads as a wrong key")
        }
        XCTAssertNotEqual(
            RegistrationRestorePresenter.message(.downloadFailed), RegistrationRestorePresenter.message(.corrupted),
            "a download failure must not read as a damaged backup"
        )
        XCTAssertNotEqual(
            RegistrationRestorePresenter.message(.cancelled), RegistrationRestorePresenter.message(.downloadFailed)
        )
    }

    func testEachPhaseHasItsTitleAndTheGroupLabelsCountTo16() {
        let phases: [RegistrationRestorePhase] = [.offer, .entering, .restoring, .restored]
        XCTAssertEqual(Set(phases.map(RegistrationRestorePresenter.title)).count, phases.count)
        XCTAssertEqual(RegistrationRestorePresenter.groupLabel(0), "Group 1 of 16")
        XCTAssertEqual(RegistrationRestorePresenter.groupLabel(15), "Group 16 of 16")
    }

    func testTheRestoredBodyPromisesDownloadsOnlyWhenAMediaPassFollows() {
        XCTAssertTrue(RegistrationRestorePresenter.body(.restored, restoresMedia: true).contains("download next"))
        XCTAssertFalse(RegistrationRestorePresenter.body(.restored, restoresMedia: false).contains("download"))
    }
}
