import Foundation

/// The backup work directory's run directories: `backup-*` (BackupRunner) and `restore-*` (BackupRestorer, which
/// stages decrypted archive lines). A run killed, jetsammed or force-quit never reaches its `defer`, so whichever
/// operation runs next deletes what it left behind — and so does every cold launch (`sweepAtLaunch`), because after a
/// killed restore the next launch is a registered one that never offers the restore step again. Nothing here logs.
public enum BackupWorkDirectory {
    /// The cold-launch sweep of `directory`: deletes every abandoned run directory while holding
    /// `BackupOperationOwnership`, so a run already live in this process is never touched (then nothing is swept).
    public static func sweepAtLaunch(in directory: URL) {
        guard BackupOperationOwnership.acquire() else { return }
        defer { BackupOperationOwnership.release() }
        sweepAbandonedRuns(in: directory)
    }

    /// The prefixes of every run directory a backup operation creates.
    static let runPrefixes = ["backup-", "restore-"]

    /// Deletes every run directory in `directory`, best effort (a missing directory or a failed removal is ignored).
    /// Call ONLY while holding `BackupOperationOwnership`: then no live run exists in this process to lose its files.
    static func sweepAbandonedRuns(in directory: URL) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries where runPrefixes.contains(where: entry.lastPathComponent.hasPrefix) {
            try? manager.removeItem(at: entry)
        }
    }
}
