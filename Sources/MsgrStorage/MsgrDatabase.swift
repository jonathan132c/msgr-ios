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
/// - One serialized `DatabaseQueue` (no pool, no WAL sidecars): every read and write goes through one queue.
/// - Migrations are forward-only (`MsgrMigrations`) and run at open.
/// - On iOS the file carries `FileProtectionType.completeUntilFirstUserAuthentication`.
/// - Nothing here logs.
public final class MsgrDatabase: Sendable {
    /// The required `dbKey` length in bytes.
    public static let keyLength = 32

    /// The file name under Application Support.
    public static let fileName = "msgr.sqlite"

    /// The serialized connection. Never call LibSignalClient from inside a `write`/`read` block: GRDB forbids
    /// re-entering the queue, and libsignal calls back into the stores.
    let queue: DatabaseQueue

    /// The migration identifiers this `open` newly applied, in order (empty when the schema was already current).
    let migrationsAppliedAtOpen: [String]

    private init(queue: DatabaseQueue, migrationsAppliedAtOpen: [String]) {
        self.queue = queue
        self.migrationsAppliedAtOpen = migrationsAppliedAtOpen
    }

    /// `Application Support/msgr.sqlite`, creating the Application Support directory when absent.
    public static func defaultURL() throws(MsgrStorageError) -> URL {
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            return directory.appendingPathComponent(fileName, isDirectory: false)
        } catch {
            throw .couldNotOpenDatabase
        }
    }

    /// Opens (creating when new) the encrypted database at `url`, keyed from `keychain`'s `dbKey`; see the type's
    /// invariants for the order of checks.
    public static func open(at url: URL, keychain: any KeychainStoring) throws(MsgrStorageError) -> MsgrDatabase {
        // Recorded before anything can create the file.
        let fileExisted = FileManager.default.fileExists(atPath: url.path)
        let key = try databaseKey(keychain: keychain, fileExists: fileExisted)

        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.usePassphrase(key)
            try db.execute(sql: "PRAGMA cipher_memory_security = ON")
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

        #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        #endif

        return MsgrDatabase(queue: queue, migrationsAppliedAtOpen: applied)
    }

    /// Runs the migrator; returns the identifiers this call newly applied, in order.
    func migrate() throws -> [String] {
        try Self.migrate(queue)
    }

    /// `PRAGMA cipher_version`: non-nil only when SQLCipher (not the system SQLite) is linked.
    func cipherVersion() throws -> String? {
        try queue.read { db in try String.fetchOne(db, sql: "PRAGMA cipher_version") }
    }

    /// Closes the connection; later use of this instance throws.
    func close() throws {
        try queue.close()
    }

    private static func migrate(_ queue: DatabaseQueue) throws -> [String] {
        let migrator = MsgrMigrations.migrator
        let before = try queue.read { db in try migrator.appliedIdentifiers(db) }
        try migrator.migrate(queue)
        let after = try queue.read { db in try migrator.appliedIdentifiers(db) }
        return migrator.migrations.filter { after.contains($0) && !before.contains($0) }
    }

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
