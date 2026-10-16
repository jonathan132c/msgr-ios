import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity

/// LibSignalClient's six protocol stores over the encrypted database, as one object.
///
/// Invariants:
/// - Callbacks use one `database.queue.write` transaction (reads included), or reuse the connection owned by
///   `withTransaction` through its scoped StoreContext. LibSignal never re-enters the GRDB queue.
/// - Records are stored as their `serialize()` bytes and rebuilt only through LibSignalClient's `init(bytes:)`;
///   no field of a record is ever parsed here.
/// - `identityKeyPair()` and `localRegistrationId()` read the Keychain items registration wrote (`CredentialStore`);
///   nothing caches them.
/// - Identity trust: the first key for an address is trusted on first use — or `verified` when another device row of
///   the same account already holds that exact key verified (the user verified the account, not one device). A
///   DIFFERENT key replaces the row, is reported as `.replacedExisting` and is `changedUnverified` (the verified flag
///   is cleared) — refused for `.sending` until the user accepts it (`acceptIdentityChange(forName:)`, or
///   `markIdentityTrusted(for:)`). Receiving is never refused.
/// - Safety-number change notice (MSGR-2.7-IOS): in the SAME transaction that replaced the key, a body-less incoming
///   `identityChanged` system row is inserted into the peer's direct conversation (when one exists) at `now()`, once
///   per new key — another device row already holding the new key means the notice was already written. The unread
///   count is not touched.
/// - A scoped context is valid only inside its synchronous operation, on its owning queue. Nothing here logs.
public final class MsgrSignalProtocolStore: Sendable {
    let database: MsgrDatabase
    let keychain: any KeychainStoring
    /// The clock the change notice is timestamped with.
    let now: @Sendable () -> Date

    public init(
        database: MsgrDatabase,
        keychain: any KeychainStoring,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.database = database
        self.keychain = keychain
        self.now = now
    }

    /// The user re-trusted the current key for `address` (for example after comparing safety numbers): sending to it
    /// is allowed again. A no-op when no key is stored.
    public func markIdentityTrusted(for address: ProtocolAddress) throws {
        let name = address.name
        let deviceId = address.deviceId
        try database.queue.write { db in
            try db.execute(
                sql: "UPDATE identity_keys SET trust = ? WHERE address = ? AND device_id = ?",
                arguments: [IdentityTrust.verified.rawValue, name, deviceId]
            )
        }
    }

    /// The stored trust state for `address`, or nil when no key is stored.
    public func identityTrust(for address: ProtocolAddress) throws -> IdentityTrust? {
        let name = address.name
        let deviceId = address.deviceId
        let raw = try database.queue.write { db in
            try Int.fetchOne(
                db,
                sql: "SELECT trust FROM identity_keys WHERE address = ? AND device_id = ?",
                arguments: [name, deviceId]
            )
        }
        guard let raw else { return nil }
        guard let trust = IdentityTrust(rawValue: raw) else { throw MsgrStorageError.corruptRecord }
        return trust
    }

    /// Whether the Kyber prekey `id` was marked used; nil when absent.
    public func isKyberPreKeyUsed(id: UInt32) throws -> Bool? {
        try database.queue.write { db in
            try Bool.fetchOne(db, sql: "SELECT used FROM kyber_pre_keys WHERE id = ?", arguments: [id])
        }
    }

    /// The device ids of `name` (an aci, as the protocol address names it) that hold a session with a usable sending
    /// chain at `now`, ascending: the devices a message can be encrypted to without fetching a bundle. The rows are
    /// read
    /// in one transaction; the records are parsed by LibSignalClient only after it ends.
    public func activeSessionDeviceIds(for name: String, now: Date = Date()) throws -> [UInt32] {
        let rows = try database.queue.write { db in
            try Row.fetchAll(
                db,
                sql: "SELECT device_id, record FROM sessions WHERE address = ? ORDER BY device_id",
                arguments: [name]
            ).map { row -> (UInt32, Data) in (row["device_id"], row["record"]) }
        }
        return try rows.compactMap { deviceId, bytes in
            try SessionRecord(bytes: bytes).hasCurrentState(now: now) ? deviceId : nil
        }
    }

    /// Archives the current session state for `address` (a 409 extra device or a 410 stale one), so the next send
    /// fetches a fresh bundle instead of encrypting to it. A no-op when no session is stored. The load, transform and
    /// store share one transaction, so another protocol operation cannot overwrite its update.
    public func archiveSession(for address: ProtocolAddress) throws {
        try withTransaction { context in
            guard let bytes = try sessionBytes(for: address, context: context) else { return }
            let record = try SessionRecord(bytes: bytes)
            record.archiveCurrentState()
            try storeSession(record, for: address, context: context)
        }
    }

    /// Archives every stored device session of `name` (an aci) through `archiveSession(for:)`: Reset secure session
    /// (MSGR-4.7-IOS), so the next send fetches fresh bundles. A no-op when none is stored.
    public func archiveSessions(forName name: String) throws {
        let sql = "SELECT device_id FROM sessions WHERE address = ? ORDER BY device_id"
        for deviceId in try database.queue.write({ db in try UInt32.fetchAll(db, sql: sql, arguments: [name]) }) {
            try archiveSession(for: ProtocolAddress(name: name, deviceId: deviceId))
        }
    }

    /// One statement's single BLOB, read inside the write queue.
    func recordBytes(
        sql: String,
        arguments: StatementArguments,
        context: StoreContext = NullContext()
    ) throws -> Data? {
        try database
            .withProtocolDatabase(context: context) { db in try Data.fetchOne(db, sql: sql, arguments: arguments) }
    }

    private func sessionBytes(for address: ProtocolAddress, context: StoreContext = NullContext()) throws -> Data? {
        try recordBytes(
            sql: "SELECT record FROM sessions WHERE address = ? AND device_id = ?",
            arguments: [address.name, address.deviceId],
            context: context
        )
    }
}

// MARK: PreKeyStore

extension MsgrSignalProtocolStore: PreKeyStore {
    public func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        guard let bytes = try recordBytes(
            sql: "SELECT record FROM pre_keys WHERE id = ?",
            arguments: [id],
            context: context
        ) else {
            throw SignalError.invalidKeyIdentifier("no prekey with this identifier")
        }
        return try PreKeyRecord(bytes: bytes)
    }

    public func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        let bytes = record.serialize()
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO pre_keys (id, record) VALUES (?, ?)",
                arguments: [id, bytes]
            )
        }
    }

    public func removePreKey(id: UInt32, context: StoreContext) throws {
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(sql: "DELETE FROM pre_keys WHERE id = ?", arguments: [id])
        }
    }
}

// MARK: SignedPreKeyStore

extension MsgrSignalProtocolStore: SignedPreKeyStore {
    public func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> SignedPreKeyRecord {
        let bytes = try recordBytes(
            sql: "SELECT record FROM signed_pre_keys WHERE id = ?",
            arguments: [id],
            context: context
        )
        guard let bytes else {
            throw SignalError.invalidKeyIdentifier("no signed prekey with this identifier")
        }
        return try SignedPreKeyRecord(bytes: bytes)
    }

    public func storeSignedPreKey(_ record: SignedPreKeyRecord, id: UInt32, context: StoreContext) throws {
        let bytes = record.serialize()
        let createdAt = Int64(clamping: record.timestamp)
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO signed_pre_keys (id, record, created_at) VALUES (?, ?, ?)",
                arguments: [id, bytes, createdAt]
            )
        }
    }
}

// MARK: KyberPreKeyStore

extension MsgrSignalProtocolStore: KyberPreKeyStore {
    public func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        let bytes = try recordBytes(
            sql: "SELECT record FROM kyber_pre_keys WHERE id = ?",
            arguments: [id],
            context: context
        )
        guard let bytes else {
            throw SignalError.invalidKeyIdentifier("no kyber prekey with this identifier")
        }
        return try KyberPreKeyRecord(bytes: bytes)
    }

    /// Stores (or replaces) a Kyber prekey; a replaced record starts unused again.
    public func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws {
        let bytes = record.serialize()
        let createdAt = Int64(clamping: record.timestamp)
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO kyber_pre_keys (id, record, created_at, used) VALUES (?, ?, ?, 0)",
                arguments: [id, bytes, createdAt]
            )
        }
    }

    /// Records that a session was established from Kyber prekey `id` (LibSignalClient calls this while processing a
    /// PreKeySignalMessage):
    /// - a one-time record (`last_resort = 0`) is marked `used = 1`; one already used throws
    ///   `SignalError.invalidMessage("kyber prekey reused")`, because the server serves and pops each one-time key
    /// once;
    /// - a last-resort record (`last_resort = 1`) is shared by every sender, so it is never marked used; instead the
    ///   triple (id, `signedPreKeyId`, `baseKey`) is recorded and a repeat throws
    ///   `SignalError.invalidMessage("reused base key")`, as libsignal's in-memory store does.
    /// An unknown id throws `invalidKeyIdentifier`.
    public func markKyberPreKeyUsed(
        id: UInt32,
        signedPreKeyId: UInt32,
        baseKey: PublicKey,
        context: StoreContext
    ) throws {
        let baseKeyBytes = baseKey.serialize()
        let outcome: KyberUse = try database.withProtocolDatabase(context: context) { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT used, last_resort FROM kyber_pre_keys WHERE id = ?",
                arguments: [id]
            ) else { return .unknown }
            let lastResort: Bool = row["last_resort"]
            if lastResort {
                let seen = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT 1 FROM kyber_base_keys_seen WHERE kyber_id = ? AND signed_pre_key_id = ? AND base_key = ?
                    """,
                    arguments: [id, signedPreKeyId, baseKeyBytes]
                ) ?? false
                guard !seen else { return .reusedBaseKey }
                try db.execute(
                    sql: "INSERT INTO kyber_base_keys_seen (kyber_id, signed_pre_key_id, base_key) VALUES (?, ?, ?)",
                    arguments: [id, signedPreKeyId, baseKeyBytes]
                )
                return .recorded
            }
            let used: Bool = row["used"]
            guard !used else { return .reusedOneTime }
            try db.execute(sql: "UPDATE kyber_pre_keys SET used = 1 WHERE id = ?", arguments: [id])
            return .recorded
        }
        switch outcome {
        case .recorded:
            return
        case .unknown:
            throw SignalError.invalidKeyIdentifier("no kyber prekey with this identifier")
        case .reusedOneTime:
            throw SignalError.invalidMessage("kyber prekey reused")
        case .reusedBaseKey:
            throw SignalError.invalidMessage("reused base key")
        }
    }
}

/// What one `markKyberPreKeyUsed` transaction found; the error is thrown after the write block commits or rolls back.
private enum KyberUse {
    case recorded
    case unknown
    case reusedOneTime
    case reusedBaseKey
}

// MARK: SessionStore

extension MsgrSignalProtocolStore: SessionStore {
    public func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        let bytes = try sessionBytes(for: address, context: context)
        return try bytes.map { try SessionRecord(bytes: $0) }
    }

    public func loadExistingSessions(
        for addresses: [ProtocolAddress],
        context: StoreContext
    ) throws -> [SessionRecord] {
        try addresses.map { address in
            guard let bytes = try sessionBytes(for: address, context: context) else {
                throw SignalError.sessionNotFound("no session for a requested address")
            }
            return try SessionRecord(bytes: bytes)
        }
    }

    public func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context: StoreContext) throws {
        let bytes = record.serialize()
        let name = address.name
        let deviceId = address.deviceId
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO sessions (address, device_id, record) VALUES (?, ?, ?)",
                arguments: [name, deviceId, bytes]
            )
        }
    }
}

// MARK: SenderKeyStore

extension MsgrSignalProtocolStore: SenderKeyStore {
    public func storeSenderKey(
        from sender: ProtocolAddress,
        distributionId: UUID,
        record: SenderKeyRecord,
        context: StoreContext
    ) throws {
        let bytes = record.serialize()
        let name = sender.name
        let deviceId = sender.deviceId
        let distribution = distributionId.uuidString
        try database.withProtocolDatabase(context: context) { db in
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO sender_keys (sender, device_id, distribution_id, record) VALUES (?, ?, ?, ?)
                """,
                arguments: [name, deviceId, distribution, bytes]
            )
        }
    }

    public func loadSenderKey(
        from sender: ProtocolAddress,
        distributionId: UUID,
        context: StoreContext
    ) throws -> SenderKeyRecord? {
        let bytes = try recordBytes(
            sql: "SELECT record FROM sender_keys WHERE sender = ? AND device_id = ? AND distribution_id = ?",
            arguments: [sender.name, sender.deviceId, distributionId.uuidString],
            context: context
        )
        return try bytes.map { try SenderKeyRecord(bytes: $0) }
    }
}
