import Foundation

extension MsgrDatabase {
    /// The SQLite sidecar suffixes a database file can have next to it (rollback journal, WAL and its shared memory).
    static let sidecarSuffixes = ["-journal", "-wal", "-shm"]

    /// Every file that can hold the database's bytes: `databaseURL` itself and its sidecars. A caller that erases the
    /// database (MSGR-32.8-IOS's unlink wipe) asks here instead of spelling sidecar names, so a new sidecar can never
    /// be missed by one place and caught by another. Pure: it touches no file.
    public static func fileURLs(at databaseURL: URL) -> [URL] {
        let directory = databaseURL.deletingLastPathComponent()
        let name = databaseURL.lastPathComponent
        return [databaseURL] + sidecarSuffixes.map {
            directory.appendingPathComponent(name + $0, isDirectory: false)
        }
    }
}
