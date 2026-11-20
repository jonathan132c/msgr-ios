import Foundation
import MsgrProtocol

/// What one `app.msgr.backup` run did.
enum BackupTaskOutcome: Equatable, Sendable {
    /// One backup uploaded and recorded at this ms time.
    case uploaded(Int64)
    /// Deferred by the schedule's rules (not a failure).
    case deferred(BackupSchedule.Decision)
    /// The coordinator (or the store) refused or failed: never reported to the OS as a success.
    case failed(BackupRunFailure)

    /// What `BGTask.setTaskCompleted(success:)` is told: only an upload or a rule-based deferral is a success.
    var completedSuccessfully: Bool {
        switch self {
        case .uploaded, .deferred: true
        case .failed: false
        }
    }
}

/// The launch-registered `app.msgr.backup` handler (MSGR-9.7-IOS): read the path and the last recorded success, decide
/// with `BackupSchedule`, run the SAME coordinator Back up now runs (`LiveBackupRunning.runCoordinator`, so the active
/// free / paid tier, the paid media and the process-wide single-flight are shared) and ALWAYS submit the next request
/// for 03:00 local — after an upload, a failure or a deferral alike, before the outcome is reported.
///
/// `.busy` (Back up now is running), an unconfigured backup, unreadable keys (a locked phone) and a paid tier without
/// its provider are all failures, never a silent successful no-op. Everything is injected (the path, the clock, the
/// calendar, the submitter), so `swift test` drives it without an OS scheduler or a network monitor.
struct BackupTaskHandler: Sendable {
    /// The production runner: the coordinator wiring Back up now uses.
    let running: LiveBackupRunning
    let readPath: @Sendable () async -> BackupPathStatus
    let submit: @Sendable (BackupSchedule.Request) -> Void
    var now: @Sendable () -> Date = { Date() }
    var calendar: Calendar = .current

    func handle() async -> BackupTaskOutcome {
        let outcome = await decideAndRun()
        submit(BackupSchedule.request(after: now(), calendar: calendar))
        return outcome
    }

    private func decideAndRun() async -> BackupTaskOutcome {
        let path = await readPath()
        let lastSuccess: Int64?
        do {
            lastSuccess = try running.recordedLastSuccess()
        } catch {
            return .failed(error)
        }
        let nowMillis = Int64((now().timeIntervalSince1970 * 1000).rounded())
        switch BackupSchedule.decide(path: path, lastSuccess: lastSuccess, now: nowMillis) {
        case .run:
            do throws(BackupRunFailure) {
                return try await .uploaded(running.runCoordinator())
            } catch {
                return .failed(error)
            }
        case let deferred:
            return .deferred(deferred)
        }
    }
}
