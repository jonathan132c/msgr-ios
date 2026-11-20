import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-9.7-IOS AC4 at the model layer: Turn off asks first (the confirmation names the consequence in the design's
/// words), sends nothing on Cancel, reports Off only after the lifecycle succeeded, and on a failed deletion keeps the
/// configured screen with a message that never claims the stored backup was deleted.
@MainActor
final class BackupSetupModelOffTests: XCTestCase {
    /// Scripted Turn off: records calls, answers `result`.
    private final class ScriptedLifecycle: BackupLifecycleManaging, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let result: BackupOffError?

        init(result: BackupOffError? = nil) {
            self.result = result
        }

        var calls: Int {
            lock.withLock { count }
        }

        func turnOff() async throws(BackupOffError) {
            lock.withLock { count += 1 }
            if let result {
                throw result
            }
        }
    }

    private var reported: [BackupState] = []

    private func makeModel(_ lifecycle: ScriptedLifecycle) -> BackupSetupModel {
        var configured = true
        let model = BackupSetupModel(
            enroller: PrivacySettingsFixture.BackupService(),
            pasteboard: NoPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            readState: { configured ? .configured(.on) : .unconfigured },
            backupOff: BackupOffModel(lifecycle: lifecycle),
            onStateChanged: { [weak self] state in
                if state == .off {
                    configured = false
                }
                self?.reported.append(state)
            }
        )
        reported = []
        return model
    }

    func testTheConfiguredScreenOffersTurnOffAndTheConfirmationNamesTheConsequence() {
        let model = makeModel(ScriptedLifecycle())
        XCTAssertEqual(model.step, .done)
        XCTAssertTrue(model.showsTurnOff)
        XCTAssertEqual(BackupSetupPresenter.turnOffLabel, "Turn off backups")
        XCTAssertEqual(BackupSetupPresenter.turnOffConfirmTitle, "Turn off backups?")
        XCTAssertTrue(
            BackupSetupPresenter.turnOffConfirmMessage.hasPrefix(BackupSetupPresenter.footnote.components(
                separatedBy: ". "
            ).last ?? "-"),
            "the consequence is the design's own sentence: Turning backups off deletes the stored copy."
        )
        XCTAssertEqual(BackupSetupPresenter.turnOffConfirmAction, "Turn off and delete")
    }

    func testCancelSendsNothing() {
        let lifecycle = ScriptedLifecycle()
        let model = makeModel(lifecycle)
        let off = model.backupOff
        off?.requestTurnOff()
        XCTAssertEqual(off?.isConfirming, true)
        off?.cancelTurnOff()
        XCTAssertEqual(off?.isConfirming, false)
        XCTAssertEqual(lifecycle.calls, 0)
        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(reported, [])
    }

    func testAConfirmedTurnOffReportsOffOnlyAfterTheLifecycleSucceeded() async throws {
        let lifecycle = ScriptedLifecycle()
        let model = makeModel(lifecycle)
        let off = try XCTUnwrap(model.backupOff)

        off.requestTurnOff()
        let succeeded = await off.confirmTurnOff()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(lifecycle.calls, 1)
        XCTAssertEqual(reported, [.off])
        XCTAssertEqual(model.configuredState, .off)
        XCTAssertEqual(model.step, .explain)
        XCTAssertTrue(model.turnedOff)
        XCTAssertFalse(model.showsTurnOff)
        XCTAssertEqual(BackupSetupPresenter.turnedOffBody, "Backups are off. The stored copy was deleted.")
    }

    func testAFailedDeletionIsReportedWithoutClaimingTheBackupWasDeleted() async throws {
        for failure in [BackupOffError.notDeleted, .cleanupIncomplete] {
            let model = makeModel(ScriptedLifecycle(result: failure))
            let off = try XCTUnwrap(model.backupOff)

            off.requestTurnOff()
            let succeeded = await off.confirmTurnOff()

            XCTAssertFalse(succeeded)
            XCTAssertEqual(off.failure, failure)
            XCTAssertEqual(reported, [], "a failed Turn off must not tell the Privacy row anything")
            XCTAssertEqual(model.configuredState, .on)
            XCTAssertEqual(model.step, .done)
            XCTAssertFalse(model.turnedOff)
            XCTAssertTrue(model.showsTurnOff, "Turn off can be retried")
        }
        XCTAssertEqual(
            BackupSetupPresenter.turnOffFailure(.notDeleted),
            "Couldn't delete your stored backup, so backups are still on. Check your connection and try again."
        )
        XCTAssertFalse(BackupSetupPresenter.turnOffFailure(.cleanupIncomplete).contains("Backups are off"))
    }

    func testNoLifecycleMeansNoTurnOff() {
        let model = BackupSetupModel(
            enroller: PrivacySettingsFixture.BackupService(),
            pasteboard: NoPasteboard(),
            printer: NoRecoveryKeyPrinter(),
            readState: { .configured(.on) },
            onStateChanged: { _ in }
        )
        XCTAssertNil(model.backupOff)
        XCTAssertFalse(model.showsTurnOff)
    }
}

private struct NoPasteboard: RecoveryKeyPasteboard {
    func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
}
