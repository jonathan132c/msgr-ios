import Foundation
import Observation

/// Back up now on the Secure backups screen (MSGR-9.4-IOS), macOS-buildable so every behaviour is pinned by
/// `swift test`.
///
/// Invariants:
/// - The Last backup row shows only what the runner reports as recorded (`BackupRunning.lastSuccess` / the time a
///   successful run returns): a failed run leaves it exactly as it was and shows the run's static error instead.
/// - One run at a time: Back up now is disabled while a run is in flight.
/// - `onSucceeded` (the setup model's hook to the Privacy row) is called only after a run succeeded.
/// - Nothing here logs.
@MainActor
@Observable
public final class BackupNowModel {
    /// The last successful backup's time; nil before the first one.
    public private(set) var lastSuccess: Date?
    /// The last run's error; cleared when a new run starts.
    public private(set) var failure: BackupNowError?
    /// Whether a run is in flight.
    public private(set) var isWorking = false
    public private(set) var mediaProgress: BackupMediaProgress?

    /// Called after a successful run (set by `BackupSetupModel`).
    @ObservationIgnored var onSucceeded: @MainActor () -> Void = {}
    @ObservationIgnored private let runner: any BackupRunning
    @ObservationIgnored private let formatDate: @Sendable (Date) -> String

    /// `formatDate` renders the Last backup time (the user's locale in production; a fixed formatter in tests).
    public init(
        runner: any BackupRunning,
        formatDate: @escaping @Sendable (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }
    ) {
        self.runner = runner
        self.formatDate = formatDate
    }

    /// Back up now is available: nothing is in flight.
    public var canBackUp: Bool {
        !isWorking
    }

    /// The Last backup row's value: "Never" before the first backup, else the formatted time.
    public var lastSuccessText: String {
        BackupSetupPresenter.lastBackupValue(lastSuccess.map(formatDate))
    }

    /// Reads the recorded last success (on appear).
    public func load() async {
        lastSuccess = await runner.lastSuccess()
        mediaProgress = await runner.mediaProgress()
    }

    /// Runs one backup: success updates Last backup and tells the setup model; a failure keeps Last backup as it was.
    @discardableResult
    public func backUpNow() async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            lastSuccess = try await runner.runBackup()
        } catch {
            failure = error
            mediaProgress = await runner.mediaProgress()
            return false
        }
        mediaProgress = await runner.mediaProgress()
        onSucceeded()
        return true
    }
}
