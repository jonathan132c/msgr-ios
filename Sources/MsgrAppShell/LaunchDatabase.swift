import Foundation
import MsgrStorage

/// The process's one `MsgrDatabase`, opened on first use and shared by every consumer (the prekey lifecycle and the
/// chat list), so the app keeps exactly one serialized `DatabaseQueue` — two queues on one file would contend for its
/// lock. A failed open is not cached: the next `database()` call tries again (the device may have been locked).
///
/// `@unchecked Sendable` because the lock guards the one mutable slot, the same precedent as `InMemoryKeychain`.
final class LaunchDatabase: @unchecked Sendable {
    private let lock = NSLock()
    private let open: @Sendable () throws(MsgrStorageError) -> MsgrDatabase
    private var opened: MsgrDatabase?

    /// `open` opens (and, for a fresh UI-test database, seeds) the database; it runs until it first succeeds.
    init(open: @escaping @Sendable () throws(MsgrStorageError) -> MsgrDatabase) {
        self.open = open
    }

    /// MSGR-32.8-IOS: drops the cached database so the next `database()` opens (or creates) afresh. The unlink wipe
    /// calls it once every consumer has stopped, before the files are unlinked. It deliberately does NOT call
    /// `MsgrDatabase.close()`: a closed queue crashes on the next suspension; unlinking an open inode is safe, and its
    /// pages are unreadable once the dbKey is gone.
    func retire() {
        lock.lock()
        defer { lock.unlock() }
        opened = nil
    }

    /// The shared database, opening it on first use.
    func database() throws(MsgrStorageError) -> MsgrDatabase {
        lock.lock()
        defer { lock.unlock() }
        if let opened {
            return opened
        }
        let database = try open()
        opened = database
        return database
    }
}
