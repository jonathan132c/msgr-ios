import Foundation
import GRDB
import MsgrSecurity
import Security

/// The one encrypted local database, `msgr.sqlite`, under SQLCipher.
///
/// Invariants:
/// - The SQLCipher key is the Keychain `dbKey` item: 32 bytes from `SecRandomCopyBytes`, created once, when neither the
///   key nor the file exists. A missing key with an existing file throws `.keyMissingForExistingDatabase` before
///   anything is created, opened or written; a Keychain READ error is `.keychainUnavailable`, never "no key".
/// - Every connection sets the key first, then `PRAGMA cipher_memory_security = ON`, and the key is verified by a read
///   before the database is handed out, so a wrong key fails at open, not at first use.
/// - One serialized `DatabaseQueue` per process (no pool): every read and write of that process goes through it.
/// - MSGR-4.21-IOS: the file lives in the App Group container (`SharedContainer`) and is shared by TWO processes, the
///   app and its Notification Service Extension. Every connection sets `busy_timeout` (`busyTimeoutMilliseconds`), so
///   a transaction waits for the other process's instead of failing at once.
/// - Rollback-journal (`DELETE`) mode, never WAL: an open WAL connection holds a shared `fcntl` lock on `msgr.sqlite`
///   for as long as it lives, even idle, and iOS kills an app suspended holding a lock on a file in the App Group
///   (`0xdead10cc`, every backgrounding). A rollback-mode connection holds a lock only inside a transaction, which
///   `suspend()` interrupts. Each open converts a WAL file left by an older build; it needs the other process closed,
///   so a busy conversion is skipped (that session stays WAL) and the next open retries. Which process decrypts an
/// envelope
///   is decided by `CrossProcessLock`, not by the database. `openExisting` never creates the file (the extension).
/// - Migrations are forward-only (`MsgrMigrations`) and run at open.
/// - On iOS the file carries `FileProtectionType.completeUntilFirstUserAuthentication`, set after migrations at every
///   open; if it cannot be set, open throws `.couldNotProtectFile` and no database is handed out.
/// - Nothing here logs.
public final class MsgrDatabase: Sendable {
    /// The required `dbKey` length in bytes.
    public static let keyLength = 32

    /// The file name under the App Group container (under Application Support before MSGR-4.21-IOS).
    public static let fileName = "msgr.sqlite"

    /// How long a connection waits for the other process's write before failing with SQLITE_BUSY.
    public static let busyTimeoutMilliseconds = 5000

    /// Interrupts statements and rolls back open transactions before this process relinquishes background time. In
    /// rollback-journal mode every access, reads included, then throws until `resume()`. Suspension is process-wide; a
    /// later foreground or background wake must hold a lease (`BackgroundDatabaseLifecycle`) before using any store.
    public static func suspend() {
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    /// Allows database access again at the start of a foreground visit or a protected background wake.
    public static func resume() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    /// The serialized connection. LibSignal inside a transaction must use protocolTransaction and its scoped context,
    /// so every callback reuses this connection instead of re-entering the queue.
    let queue: DatabaseQueue

    /// MSGR-4.27-IOS: the app and extension serialize their final notification decisions beside this database.
    let notificationLockURL: URL

    /// The migration identifiers this `open` newly applied, in order (empty when the schema was already current).
    let migrationsAppliedAtOpen: [String]

    /// The peer profile pictures the live chat-list and conversation reads resolve (MSGR-2.15-IOS), owned per database.
    let peerAvatars = PeerAvatarCache()

    private init(queue: DatabaseQueue, migrationsAppliedAtOpen: [String], fileURL: URL) {
        self.queue = queue
        self.migrationsAppliedAtOpen = migrationsAppliedAtOpen
        notificationLockURL = fileURL.appendingPathExtension("notifications.lock")
    }

    /// `msgr.sqlite` in the App Group container (MSGR-4.21-IOS); `.sharedContainerUnavailable` without the
    /// entitlement — never a fallback to Application Support.
    public static func defaultURL() throws(MsgrStorageError) -> URL {
        try SharedContainer.databaseURL(in: SharedContainer.url())
    }

    /// Opens (creating when new) the encrypted database at `url`, keyed from `keychain`'s `dbKey`; see the type's
    /// invariants for the order of checks. The last step applies the iOS file-protection class; a failure there
    /// throws `.couldNotProtectFile` instead of handing out an unprotected database.
    public static func open(at url: URL, keychain: any KeychainStoring) throws(MsgrStorageError) -> MsgrDatabase {
        try open(at: url, keychain: keychain, protectFile: protectFile(at:))
    }

    /// MSGR-4.21-IOS: opens the database at `url` only when the file already exists (`.databaseMissing` otherwise,
    /// before the Keychain is read or anything is created) — the Notification Service Extension's open: an empty
    /// database it made would sit where the app's first launch after the upgrade moves the real one.
    public static func openExisting(
        at url: URL,
        keychain: any KeychainStoring
    ) throws(MsgrStorageError) -> MsgrDatabase {
        guard FileManager.default.fileExists(atPath: url.path) else { throw .databaseMissing }
        return try open(at: url, keychain: keychain)
    }

    /// MSGR-4.21-IOS: another process (the Notification Service Extension) may have committed to this file. GRDB
    /// observes only its own connection's writes, so this tells every live observation over this database to fetch
    /// again (the chat list and an open conversation show what the extension stored). Call when the app comes to the
    /// foreground.
    public func notifyExternalChanges() throws(MsgrStorageError) {
        do {
            try queue.write { db in try db.notifyChanges(in: .fullDatabase) }
        } catch {
            throw .readFailed
        }
    }

    /// `open(at:keychain:)` with the file-protection step injected, so tests can drive its failure on macOS, where
    /// the iOS-only attribute call is not compiled.
    static func open(
        at url: URL,
        keychain: any KeychainStoring,
        protectFile: (URL) throws -> Void
    ) throws(MsgrStorageError) -> MsgrDatabase {
        // Recorded before anything can create the file.
        let fileExisted = FileManager.default.fileExists(atPath: url.path)
        let key = try databaseKey(keychain: keychain, fileExists: fileExisted)

        var configuration = Configuration()
        configuration.observesSuspensionNotifications = true
        configuration.busyMode = .timeout(TimeInterval(busyTimeoutMilliseconds) / 1000)
        configuration.prepareDatabase { db in
            try applyKey(key, to: db)
            try db.execute(sql: "PRAGMA cipher_memory_security = ON")
            // MSGR-4.21-IOS: two processes share the file (see the invariants). The key comes first: SQLCipher reads
            // nothing before it. Leaving WAL (stored in the file) needs the other process closed: try it without
            // waiting, and never fail the open over it.
            try db.execute(sql: "PRAGMA busy_timeout = 0")
            _ = try? String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE")
            try db.execute(sql: "PRAGMA busy_timeout = \(busyTimeoutMilliseconds)")
        }

        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: url.path, configuration: configuration)
            // Forces SQLCipher to decrypt page 1: a wrong key fails here with SQLITE_NOTADB.
            _ = try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }
        } catch {
            throw .couldNotOpenDatabase
        }

        let applied: [String]
        do {
            applied = try migrate(queue)
        } catch {
            throw .couldNotMigrate
        }

        // On failure the local queue is released here and GRDB closes it on deinit, as on the `.couldNotMigrate` path.
        do {
            try protectFile(url)
        } catch {
            throw .couldNotProtectFile
        }

        return MsgrDatabase(queue: queue, migrationsAppliedAtOpen: applied, fileURL: url)
    }

    /// Gives the file at `url` — and the WAL sidecars an older build may have left (MSGR-4.21-IOS) —
    /// `FileProtectionType.completeUntilFirstUserAuthentication` on iOS; a no-op elsewhere. The rollback journal is
    /// created per write transaction, so it takes the container's default class, the same one: neither target sets a
    /// `default-data-protection` entitlement, and a `Complete` default would break the extension's writes while locked.
    static func protectFile(at url: URL) throws {
        #if os(iOS)
            let sidecars = [url.path + "-wal", url.path + "-shm"].filter { FileManager.default.fileExists(atPath: $0) }
            for path in [url.path] + sidecars {
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: path
                )
            }
        #endif
    }

    /// Runs the migrator; returns the identifiers this call newly applied, in order.
    func migrate() throws -> [String] {
        try Self.migrate(queue)
    }

    /// `PRAGMA cipher_version`: non-nil only when SQLCipher (not the system SQLite) is linked.
    func cipherVersion() throws -> String? {
        try queue.read { db in try String.fetchOne(db, sql: "PRAGMA cipher_version") }
    }

    /// Tests only: ends this instance's use by checkpointing any WAL into the main file (a no-op in rollback-journal
    /// mode), so a reopen or a raw read of the file sees every committed write. MSGR-24.1-IOS: the SQLite connection
    /// itself is closed by GRDB only when
    /// the last reference goes, because a closed `DatabaseQueue` still observes the process-wide suspension
    /// notifications and GRDB would interrupt its nil connection (SIGSEGV) on the next `suspend()`.
    func close() throws {
        try queue.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
    }

    private static func migrate(_ queue: DatabaseQueue) throws -> [String] {
        let migrator = MsgrMigrations.migrator
        let before = try queue.read { db in try migrator.appliedIdentifiers(db) }
        try migrator.migrate(queue)
        let after = try queue.read { db in try migrator.appliedIdentifiers(db) }
        return migrator.migrations.filter { after.contains($0) && !before.contains($0) }
    }

    /// SQLCipher's key derivation, applied the same way by every connection — production's and every test's that opens
    /// the file directly. In a DEBUG macOS process with XCTest loaded (`swift test`, which is macOS-only) it runs ONE
    /// PBKDF2 iteration instead of SQLCipher's default 256,000: every encrypted open in the suite paid that derivation,
    /// which was most of a MsgrStorageTests test's time. Never on iOS: the app hosting `MsgrAppTests` loads XCTest yet
    /// opens the real App Group store, which the normal app and the extension key with the default. Never in a release
    /// build. The key itself is unchanged, so every encryption assertion still holds.
    static func applyKey(_ key: Data, to db: Database) throws {
        try db.usePassphrase(key)
        if fastTestKeyDerivation {
            try db.execute(sql: "PRAGMA kdf_iter = 1")
        }
    }

    #if DEBUG && os(macOS)
        static let fastTestKeyDerivation = NSClassFromString("XCTestCase") != nil
    #else
        static let fastTestKeyDerivation = false
    #endif

    /// The stored key, or a new one when neither key nor file exists. Never mints a key over an existing file.
    private static func databaseKey(keychain: any KeychainStoring, fileExists: Bool) throws(MsgrStorageError) -> Data {
        let stored: Data?
        do {
            stored = try keychain.get(.dbKey)
        } catch {
            throw .keychainUnavailable
        }
        if let stored {
            guard stored.count == keyLength else { throw .invalidKey }
            return stored
        }
        guard !fileExists else { throw .keyMissingForExistingDatabase }
        let key = try randomKey()
        do {
            try keychain.set(key, for: .dbKey)
        } catch {
            throw .keychainUnavailable
        }
        return key
    }

    private static func randomKey() throws(MsgrStorageError) -> Data {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw .couldNotGenerateKey }
        return Data(bytes)
    }
}
