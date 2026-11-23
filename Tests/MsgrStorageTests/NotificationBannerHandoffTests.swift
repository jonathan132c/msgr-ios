import Foundation
@testable import MsgrStorage
import XCTest

/// MSGR-4.27-IOS: expiry must revoke an app post even while the app holds notification ownership, and the app must
/// observe that decision after suspension / reopening. No database or notification-center callback may be needed.
@MainActor
final class NotificationBannerHandoffTests: XCTestCase {
    func testExpiryRevocationSurvivesReopeningWithoutTakingTheAppsNotificationLock() async throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let appLock = CrossProcessLock(url: url)
        defer { appLock.release() }
        let acquired = await appLock.acquire(timeout: .zero)
        XCTAssertTrue(acquired)
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "pending-message"))

        let service = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(service.revoke(messageID: "pending-message"))

        let resumedApp = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(appLock.isHeld, "expiry must not require the pending post's owner to release")
        XCTAssertTrue(resumedApp.isRevoked(messageID: "pending-message"))
        XCTAssertTrue(app.register(messageID: "next-message"))
        XCTAssertFalse(resumedApp.isRevoked(messageID: "next-message"), "a silent wake must keep its sole new banner")
    }

    func testABannerOutsideTheRecentMessageWindowCannotSupplyAReplacementCandidate() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let postedAt = Date(timeIntervalSince1970: 1000)
        let app = NotificationBannerHandoff(lockURL: url, now: { postedAt })
        XCTAssertTrue(app.register(messageID: "old-message"))
        let service = NotificationBannerHandoff(lockURL: url, now: { postedAt.addingTimeInterval(601) })

        XCTAssertNil(service.registeredMessageID(recentWithin: .seconds(600)))
        XCTAssertFalse(app.isRevoked(messageID: "old-message"), "an unrelated old banner must remain untouched")
    }

    func testExpiryBeforeRegistrationSurvivesTheLateRegistrationAndReopening() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let service = NotificationBannerHandoff(lockURL: url)
        XCTAssertNil(service.registeredMessageID(recentWithin: .seconds(600)))

        XCTAssertTrue(service.revoke(messageID: "selected-message"))
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "SELECTED-MESSAGE"))

        let resumed = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(resumed.isRevoked(messageID: "selected-message"), "registration erased expiry's handoff")
        resumed.finish(messageID: "selected-message")
        XCTAssertFalse(app.isRevoked(messageID: "selected-message"))
    }

    func testExpiryForAnotherMessagePreservesThePendingBannerAndItsOwnHandoff() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "silent-message-a"))
        let service = NotificationBannerHandoff(lockURL: url)

        XCTAssertTrue(service.revoke(messageID: "alert-message-b"))

        XCTAssertFalse(app.isRevoked(messageID: "silent-message-a"), "B's original alert cannot cover A's banner")
        XCTAssertTrue(app.isRevoked(messageID: "alert-message-b"))
        app.finish(messageID: "silent-message-a")
        XCTAssertTrue(app.register(messageID: "another-silent-message"))
        XCTAssertTrue(app.isRevoked(messageID: "alert-message-b"), "an unrelated post pruned B's pending handoff")
        XCTAssertTrue(app.register(messageID: "alert-message-b"))
        XCTAssertTrue(app.isRevoked(messageID: "alert-message-b"), "B registered after its extension expired")
    }

    func testRetiringAReplacedBannerDoesNotSelectItAgainOrEraseItsRevocation() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "banner-b"))
        XCTAssertTrue(app.revoke(messageID: "banner-b"))

        let service = NotificationBannerHandoff(lockURL: url)
        service.retireRegistration(messageID: "BANNER-B")

        let reopened = NotificationBannerHandoff(lockURL: url)
        XCTAssertNil(reopened.registeredMessageID(recentWithin: .seconds(600)))
        XCTAssertTrue(reopened.isRevoked(messageID: "banner-b"), "retirement cannot undo a late-post withdrawal")
    }

    func testTheLaunchSweepRemovesOnlyRevocationMarkersOlderThanTheirLifetime() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let service = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(service.revoke(messageID: "never-bannered"))
        let revocations = url.appendingPathExtension("revoked")
        let old = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: revocations.path).first)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-601)],
            ofItemAtPath: revocations.appendingPathComponent(old).path
        )
        XCTAssertTrue(service.revoke(messageID: "pending-registration"))

        NotificationBannerHandoff(lockURL: url).pruneRevocations(olderThan: .seconds(600))

        XCTAssertFalse(service.isRevoked(messageID: "never-bannered"), "a stale marker was left in the container")
        XCTAssertTrue(service.isRevoked(messageID: "pending-registration"), "a recent revocation must survive")
    }

    func testRetiringAnOlderBannerPreservesAnotherMessagesRegistration() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "banner-a"))
        XCTAssertTrue(app.register(messageID: "banner-b"))

        let service = NotificationBannerHandoff(lockURL: url)
        service.retireRegistration(messageID: "banner-a")

        XCTAssertEqual(service.registeredMessageID(recentWithin: .seconds(600)), "banner-b")
        XCTAssertFalse(service.isRevoked(messageID: "banner-b"))
    }

    // MSGR-11.177-IOS: the handoff's plaintext metadata lives outside the SQLCipher store, so a backup must never
    // carry it off the device.
    func testRegisteringExcludesTheBannerFileAndRevocationDirectoryFromBackups() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let app = NotificationBannerHandoff(lockURL: url)

        XCTAssertTrue(app.register(messageID: "pending-message"))

        XCTAssertTrue(try isExcludedFromBackup(url.appendingPathExtension("banner")), "banner file is backed up")
        XCTAssertTrue(try isExcludedFromBackup(url.appendingPathExtension("revoked")), "revocations are backed up")
    }

    func testRevokingExcludesEachRevocationMarkerFromBackups() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let service = NotificationBannerHandoff(lockURL: url)

        XCTAssertTrue(service.revoke(messageID: "selected-message"))

        let revocations = url.appendingPathExtension("revoked")
        let marker = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: revocations.path).first)
        XCTAssertTrue(try isExcludedFromBackup(revocations), "the revocation directory is backed up")
        XCTAssertTrue(
            try isExcludedFromBackup(revocations.appendingPathComponent(marker)),
            "a revocation marker is backed up"
        )
    }

    func testAnAtomicReRegistrationKeepsTheBannerFileExcludedFromBackups() throws {
        let directory = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notifications.lock")
        let app = NotificationBannerHandoff(lockURL: url)
        XCTAssertTrue(app.register(messageID: "banner-a"))

        XCTAssertTrue(app.register(messageID: "banner-b"))

        XCTAssertTrue(
            try isExcludedFromBackup(url.appendingPathExtension("banner")),
            "the atomic rewrite replaced the banner file without its backup exclusion"
        )
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return try XCTUnwrap(values.isExcludedFromBackup)
    }
}
