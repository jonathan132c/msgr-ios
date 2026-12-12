import CoreGraphics
import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.8-IOS: the ONE wipe over a temporary container — a real SQLCipher database, every Keychain item, the
/// attachment directory and the caches — in the order the ticket's guarantees need, idempotent and resumable.
final class DeviceWipeTests: XCTestCase {
    func testTheSeededStoreIsReallyThereBeforeTheWipe() throws {
        let fixture = try UnlinkFixture()
        // The proof below means nothing if the fixture seeded nothing: pin the baseline (red against a no-op wipe).
        XCTAssertEqual(
            fixture.survivors().filter { !$0.hasPrefix("keychain") }.sorted(),
            [
                "HD default memo", "attachments", "camera capture directory", "delivery lock", "msgr.sqlite",
                "msgr.sqlite-journal", "msgr.sqlite-shm", "msgr.sqlite-wal", "privacy cache",
            ].sorted()
        )
        XCTAssertEqual(
            KeychainItem.allCases.filter { (try? fixture.keychain.get($0)) != nil }.count,
            KeychainItem.allCases.count
        )
    }

    func testTheWipeErasesTheDatabaseTheKeysTheAttachmentsAndTheCaches() throws {
        let fixture = try UnlinkFixture()
        let wipe = fixture.makeWipe()

        XCTAssertTrue(wipe.run())

        XCTAssertEqual(fixture.survivors(), [], "something of the erased account survived the wipe")
        for item in KeychainItem.allCases {
            XCTAssertNil(try fixture.keychain.get(item), "\(item.rawValue) survived")
        }
        XCTAssertEqual(fixture.notifications.removedDelivered, 1)
        XCTAssertEqual(fixture.notifications.removedPending, 1)
    }

    func testEachGuaranteeIsErasedOnItsOwn() throws {
        let fixture = try UnlinkFixture()
        let wipe = fixture.makeWipe()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.viewedCopy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.capture.fileURL.path))

        wipe.run()

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.databaseURL.path), "the database file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: SharedContainer.attachmentsURL(in: fixture.root).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.viewedCopy.path), "a decrypted attachment copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.capture.fileURL.path), "a camera capture")
        XCTAssertNil(try fixture.keychain.get(.dbKey))
        XCTAssertNil(try fixture.keychain.get(.deviceCredential))
        XCTAssertNil(DefaultsHDDefaultMemo(suiteName: fixture.suiteName).read())
        XCTAssertFalse(fixture.preferences.remembersAnything)
    }

    /// A per-device preference about this iPad, not the account: the wipe keeps it.
    func testTheAppearanceChoiceIsKept() throws {
        let fixture = try UnlinkFixture()

        fixture.makeWipe().run()

        XCTAssertEqual(
            UserDefaults(suiteName: fixture.suiteName)?.string(forKey: "msgr.appearance.choice"), "dark"
        )
    }

    func testTheCredentialGoesFirstThenTheDatabaseKeyAndTheMarkerIsWrittenBeforeAnyDeletion() throws {
        let fixture = try UnlinkFixture()

        fixture.makeWipe().run()

        let deletes = fixture.keychain.deletes
        XCTAssertEqual(Array(deletes.prefix(2)), [KeychainItem.deviceCredential.rawValue, KeychainItem.dbKey.rawValue])
        XCTAssertEqual(Set(deletes), Set(KeychainItem.allCases.map(\.rawValue)), "every item, both access groups")
        XCTAssertEqual(
            fixture.keychain.markerExistedAtFirstDelete, true,
            "an interrupted wipe must find its marker: it is written before anything is deleted"
        )
    }

    func testAWipeThatCouldNotFinishLeavesItsMarkerAndTheNextLaunchFinishesIt() throws {
        let fixture = try UnlinkFixture()
        fixture.keychain.refuseDeletes(of: [KeychainItem.backupAuthKey.rawValue])
        let wipe = fixture.makeWipe()

        XCTAssertFalse(wipe.run(), "a Keychain item that could not be deleted is not a finished wipe")
        XCTAssertTrue(wipe.isPending)
        XCTAssertNil(try fixture.keychain.get(.deviceCredential), "the credential and the key went regardless")
        XCTAssertNil(try fixture.keychain.get(.dbKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.databaseURL.path))
        XCTAssertNotNil(try fixture.keychain.get(.backupAuthKey))

        fixture.keychain.refuseDeletes(of: [])
        XCTAssertTrue(wipe.resumeIfPending())

        XCTAssertEqual(fixture.survivors(), [])
        XCTAssertFalse(wipe.isPending)
    }

    /// Without its marker an interrupted erase could never resume, so a marker that cannot be written deletes nothing.
    func testAMarkerThatCannotBeWrittenAbortsBeforeAnythingIsDeleted() throws {
        let fixture = try UnlinkFixture()
        let wipe = fixture.makeWipe()
        // A directory where the marker file goes: `createFile` cannot write it.
        try FileManager.default.createDirectory(at: wipe.markerURL, withIntermediateDirectories: false)

        XCTAssertFalse(wipe.run(), "an erase without its marker reported complete")

        XCTAssertEqual(fixture.keychain.deletes, [], "something was deleted without a marker")
        XCTAssertNotNil(try fixture.keychain.get(.deviceCredential))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.databaseURL.path))
    }

    /// The plaintext scratch (a picked file's copy, a voice recording) is erased with everything else.
    func testThePlaintextScratchIsErased() throws {
        let fixture = try UnlinkFixture()
        let scratch = [AttachmentScratch.outgoingName, AttachmentScratch.voiceName].map {
            AttachmentScratch.directory($0, in: fixture.temporary)
        }
        for directory in scratch {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("plaintext".utf8).write(to: directory.appendingPathComponent("file"))
        }

        XCTAssertTrue(fixture.makeWipe().run())

        for directory in scratch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), directory.lastPathComponent)
        }
    }

    /// A backup / restore run directory the sweep could not delete (a live run holds the ownership, or the delete
    /// failed) keeps the marker, so the next launch finishes the erase.
    func testABackupRunThatSurvivesKeepsTheMarker() throws {
        let fixture = try UnlinkFixture()
        let backups = LiveBackupRunning.workDirectory(in: fixture.temporary)
        let run = backups.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        try Data("staged lines".utf8).write(to: run.appendingPathComponent("lines"))
        // A read-only work directory: the sweep's delete of the run directory fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: backups.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backups.path) }
        let wipe = fixture.makeWipe()

        XCTAssertFalse(wipe.run(), "staged restore lines survived a wipe that reported complete")
        XCTAssertTrue(wipe.isPending)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: backups.path)
        XCTAssertTrue(wipe.resumeIfPending())
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.path))
        XCTAssertFalse(wipe.isPending)
    }

    func testResumeDoesNothingWithoutAMarker() throws {
        let fixture = try UnlinkFixture()
        let wipe = fixture.makeWipe()

        XCTAssertTrue(wipe.resumeIfPending())

        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.databaseURL.path), "an untouched store was wiped")
        XCTAssertNotNil(try fixture.keychain.get(.dbKey))
        XCTAssertEqual(fixture.keychain.deletes, [])
    }

    func testTheWipeIsIdempotent() throws {
        let fixture = try UnlinkFixture()
        let wipe = fixture.makeWipe()

        XCTAssertTrue(wipe.run())
        XCTAssertTrue(wipe.run(), "a second run over nothing is a finished wipe, not a failure")

        XCTAssertEqual(fixture.survivors(), [])
    }

    /// The shell's launch retires the open handle, so a wiped account's database is never read again from memory.
    func testRetireDropsTheOpenDatabaseSoTheNextUseOpensAfresh() throws {
        let fixture = try UnlinkFixture()
        let url = fixture.databaseURL
        let keychain = fixture.keychain
        let launch = LaunchDatabase { () throws(MsgrStorageError) in
            try MsgrDatabase.open(at: url, keychain: keychain)
        }
        let first = try launch.database()
        XCTAssertTrue(try first === (launch.database()))

        launch.retire()

        XCTAssertFalse(try first === (launch.database()))
    }

    func testTheMemoryCleanerForgetsThePrivacyCacheAndDecodedPictures() throws {
        let fixture = try UnlinkFixture()
        let picture = try UnlinkFixture.jpeg()
        let before = try XCTUnwrap(MsgrAvatarDecoder.image(from: picture, maxPixelSize: 40))
        XCTAssertTrue(before === MsgrAvatarDecoder.image(from: picture, maxPixelSize: 40), "the decode is cached")
        XCTAssertTrue(fixture.preferences.remembersAnything)

        DeviceWipe.memoryCleaner(preferences: fixture.preferences, profiles: fixture.profiles)()

        XCTAssertFalse(fixture.preferences.remembersAnything)
        let after = try XCTUnwrap(MsgrAvatarDecoder.image(from: picture, maxPixelSize: 40))
        XCTAssertFalse(before === after, "the cached decode survived")
    }
}
