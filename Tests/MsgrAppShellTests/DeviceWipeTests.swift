import CoreGraphics
import Foundation
@testable import MsgrAppShell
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
