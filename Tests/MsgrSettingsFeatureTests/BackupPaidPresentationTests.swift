import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

@MainActor
final class BackupPaidPresentationTests: XCTestCase {
    private struct Pasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }

    private actor TierChanges: BackupTierChanging {
        let granted: BackupTier?
        private(set) var intents: [BackupTier] = []

        init(granted: BackupTier?) {
            self.granted = granted
        }

        func changeTier(to tier: BackupTier) async throws(BackupEnrollError) -> BackupTier {
            intents.append(tier)
            guard let granted else { throw .failed }
            return granted
        }
    }

    private struct Enrollment: BackupEnrolling {
        func enroll(_: RecoveryKey, tier _: BackupTier) async throws(BackupEnrollError) {}
    }

    private actor PartialRuns: BackupRunning {
        private(set) var calls = 0

        func lastSuccess() async -> Date? {
            Date(timeIntervalSince1970: 42)
        }

        func runBackup() async throws(BackupNowError) -> Date {
            calls += 1
            if calls == 1 {
                throw .failed
            }
            return Date(timeIntervalSince1970: 84)
        }

        func mediaProgress() async -> BackupMediaProgress? {
            BackupMediaProgress(completed: min(calls, 2), required: 2)
        }
    }

    func testGrantedTierOverridesIntentAndDenialKeepsConfirmedSelectionWithoutRunningBackup() async {
        for granted in [BackupTier.free, nil] {
            let changes = TierChanges(granted: granted)
            let runs = PartialRuns()
            let now = BackupNowModel(runner: runs)
            let model = BackupSetupModel(
                enroller: Enrollment(), pasteboard: Pasteboard(), printer: NoRecoveryKeyPrinter(),
                readState: { .configured(.pendingFirstBackup) }, backupNow: now, tierChanging: changes,
                readActiveTier: { .free }, onStateChanged: { _ in }
            )
            await now.load()
            let before = now.lastSuccess
            model.tier = .paid
            let changed = await model.applyTierSelection()
            XCTAssertEqual(changed, granted != nil)
            XCTAssertEqual(model.activeTier, .free)
            XCTAssertEqual(model.tier, .free)
            XCTAssertEqual(model.configuredState, .pendingFirstBackup)
            XCTAssertEqual(now.lastSuccess, before)
            XCTAssertEqual(model.failure, granted == nil ? .couldNotChangeTier : nil)
            let intents = await changes.intents
            let calls = await runs.calls
            XCTAssertEqual(intents, [.paid])
            XCTAssertEqual(calls, 0, "applying a provider selection started a substitute backup")
        }
    }

    func testPartialMediaProgressDoesNotAdvanceLastBackupOrReportSuccess() async {
        let runs = PartialRuns()
        let now = BackupNowModel(runner: runs)
        var succeeded = 0
        now.onSucceeded = { succeeded += 1 }
        await now.load()
        XCTAssertEqual(now.lastSuccess, Date(timeIntervalSince1970: 42))
        let first = await now.backUpNow()
        XCTAssertFalse(first)
        XCTAssertEqual(now.lastSuccess, Date(timeIntervalSince1970: 42))
        XCTAssertEqual(now.mediaProgress, BackupMediaProgress(completed: 1, required: 2))
        XCTAssertEqual(succeeded, 0)
        let second = await now.backUpNow()
        XCTAssertTrue(second)
        XCTAssertEqual(now.lastSuccess, Date(timeIntervalSince1970: 84))
        XCTAssertEqual(now.mediaProgress, BackupMediaProgress(completed: 2, required: 2))
        XCTAssertEqual(succeeded, 1)
    }
}
