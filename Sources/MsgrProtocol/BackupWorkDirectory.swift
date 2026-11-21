import Foundation

/// The backup work directory's run directories: `backup-*` (BackupRunner) and `restore-*` (BackupRestorer, which
/// stages decrypted archive lines). A run killed, jetsammed or force-quit never reaches its `defer`, so whichever
/// operation runs next deletes what it left behind. Nothing here logs.
enum BackupWorkDirectory {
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
