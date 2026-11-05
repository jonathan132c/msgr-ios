import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-9.4-IOS AC3 / AC5 at the feature: Back up now shows the recorded last success, a success replaces it and turns
/// the configured screen (and the Privacy row) On, a failure shows its static error and leaves Last backup exactly as
/// it was, the button is disabled while a run is in flight, and the paid-not-active and free-tier copy is exact.
@MainActor
final class BackupNowModelTests: XCTestCase {
    private static let prior = Date(timeIntervalSince1970: 1_768_478_400)
    private static let next = Date(timeIntervalSince1970: 1_768_482_000)

    /// A scripted runner whose run waits for `release()` (so "in flight" is observable without sleeping).
    private actor ScriptedRunner: BackupRunning {
        private let outcome: Result<Date, BackupNowError>
        private var recorded: Date?
        private var gate: CheckedContinuation<Void, Never>?
        private var gated: Bool
        private var started: (@Sendable () -> Void)?

        init(prior: Date?, outcome: Result<Date, BackupNowError>, gated: Bool = false) {
            recorded = prior
            self.outcome = outcome
            self.gated = gated
        }

        func onStart(_ body: @escaping @Sendable () -> Void) {
            started = body
        }

        func release() {
            gated = false
            gate?.resume()
            gate = nil
        }

        func lastSuccess() async -> Date? {
            recorded
        }

        func runBackup() async throws(BackupNowError) -> Date {
            started?()
            if gated {
                await withCheckedContinuation { gate = $0 }
            }
            switch outcome {
            case let .success(date):
                recorded = date
                return date
            case let .failure(error):
                throw error
            }
        }
    }

    private nonisolated static func format(_ date: Date) -> String {
        "t=\(Int(date.timeIntervalSince1970))"
    }

    private func setup(
        runner: any BackupRunning,
        states: @escaping @MainActor (BackupState) -> Void
    ) -> BackupSetupModel {
        BackupSetupModel(
            enroller: PrivacySettingsFixture.BackupService(),
            pasteboard: NullPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            readState: { .configured(.pendingFirstBackup) },
            backupNow: BackupNowModel(runner: runner, formatDate: { Self.format($0) }),
            onStateChanged: states
        )
    }

    func testASuccessfulRunShowsTheRecordedTimeAndTurnsBackupsOn() async throws {
        var states: [BackupState] = []
        let model = setup(runner: ScriptedRunner(prior: Self.prior, outcome: .success(Self.next))) { states.append($0) }
        let backupNow = try XCTUnwrap(model.backupNow)
        XCTAssertTrue(model.showsBackupNow)
        await backupNow.load()
        XCTAssertEqual(backupNow.lastSuccessText, Self.format(Self.prior))

        let succeeded = await backupNow.backUpNow()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(backupNow.lastSuccessText, Self.format(Self.next))
        XCTAssertNil(backupNow.failure)
        XCTAssertEqual(model.configuredState, .on)
        XCTAssertEqual(states.last, .on, "the Privacy row is told On only after a success")
        XCTAssertFalse(BackupSetupPresenter.doneBody(for: model.configuredState).contains("first backup hasn't run"))
    }

    func testAFailedRunShowsItsErrorAndKeepsLastBackup() async throws {
        var states: [BackupState] = []
        let model = setup(runner: ScriptedRunner(prior: Self.prior, outcome: .failure(.failed))) { states.append($0) }
        let backupNow = try XCTUnwrap(model.backupNow)
        await backupNow.load()
        let before = backupNow.lastSuccessText

        let succeeded = await backupNow.backUpNow()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(backupNow.failure, .failed)
        XCTAssertEqual(backupNow.lastSuccessText, before, "a failed upload must not change Last backup")
        XCTAssertEqual(model.configuredState, .pendingFirstBackup)
        XCTAssertFalse(states.contains(.on))
    }

    func testAnInactivePaidTierSaysSoAndRecordsNothing() async throws {
        var states: [BackupState] = []
        let model = setup(runner: ScriptedRunner(prior: nil, outcome: .failure(.paidTierNotActive))) {
            states.append($0)
        }
        let backupNow = try XCTUnwrap(model.backupNow)
        await backupNow.load()
        XCTAssertEqual(backupNow.lastSuccessText, "Never")

        await backupNow.backUpNow()

        XCTAssertEqual(backupNow.failure, .paidTierNotActive)
        XCTAssertEqual(backupNow.lastSuccessText, "Never")
        XCTAssertFalse(states.contains(.on))
        XCTAssertEqual(
            BackupSetupPresenter.backUpNowFailure(.paidTierNotActive),
            "The paid tier isn't active yet, so nothing was backed up. Free backups were not used instead."
        )
    }

    func testBackUpNowIsDisabledWhileARunIsInFlight() async throws {
        let runner = ScriptedRunner(prior: Self.prior, outcome: .success(Self.next), gated: true)
        let model = setup(runner: runner) { _ in }
        let backupNow = try XCTUnwrap(model.backupNow)
        let started = expectation(description: "the run started")
        await runner.onStart { started.fulfill() }

        let run = Task { await backupNow.backUpNow() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertTrue(backupNow.isWorking)
        XCTAssertFalse(backupNow.canBackUp)
        let second = await backupNow.backUpNow()
        XCTAssertFalse(second, "a second run must not start while one is in flight")

        await runner.release()
        let first = await run.value
        XCTAssertTrue(first)
        XCTAssertTrue(backupNow.canBackUp)
    }

    func testTheCopyIsExact() {
        XCTAssertEqual(
            BackupSetupPresenter.backUpNowFailure(.tooLarge),
            "Your backup is larger than the free tier allows"
        )
        XCTAssertEqual(BackupSetupPresenter.backUpNowLabel, "Back up now")
        XCTAssertEqual(BackupSetupPresenter.lastBackupLabel, "Last backup")
        XCTAssertEqual(BackupSetupPresenter.lastBackupValue(nil), "Never")
        XCTAssertEqual(BackupSetupPresenter.lastBackupValue("15 Jan 2026, 12:00"), "15 Jan 2026, 12:00")
        XCTAssertNotEqual(
            BackupSetupPresenter.backUpNowFailure(.failed),
            BackupSetupPresenter.backUpNowFailure(.notConfigured)
        )
    }

    func testWithoutARunnerTheConfiguredScreenOffersNoBackUpNow() {
        let model = BackupSetupModel(
            enroller: PrivacySettingsFixture.BackupService(),
            pasteboard: NullPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            readState: { .configured(.pendingFirstBackup) },
            onStateChanged: { _ in }
        )
        XCTAssertNil(model.backupNow)
        XCTAssertFalse(model.showsBackupNow)
    }

    private struct NullPasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }
}
