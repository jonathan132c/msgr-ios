import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity

/// LibSignalClient's six protocol stores over the encrypted database, as one object.
///
/// Invariants:
/// - Every method body is exactly one `database.queue.write` transaction (reads included), and nothing calls back into
///   LibSignalClient from inside it — GRDB forbids re-entering the queue.
/// - Records are stored as their `serialize()` bytes and rebuilt only through LibSignalClient's `init(bytes:)`;
///   no field of a record is ever parsed here.
/// - `identityKeyPair()` and `localRegistrationId()` read the Keychain items registration wrote (`CredentialStore`);
///   nothing caches them.
/// - Identity trust: the first key for an address is trusted on first use; a DIFFERENT key replaces the row, is
///   reported as `.replacedExisting` and is `changedUnverified` — refused for `.sending` until
///   `markIdentityTrusted(for:)`. Receiving is never refused (the safety-number change is shown, not
///   enforced).
/// - The `context` parameter is ignored. Nothing here logs.
public final class MsgrSignalProtocolStore: Sendable {
    let database: MsgrDatabase
    let keychain: any KeychainStoring

    public init(database: MsgrDatabase, keychain: any KeychainStoring) {
        self.database = database
        self.keychain = keychain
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
    /// fetches a fresh bundle instead of encrypting to it. A no-op when no session is stored. Load and store are each
    /// their own transaction; LibSignalClient runs between them, never inside one.
    public func archiveSession(for address: ProtocolAddress) throws {
        guard let bytes = try sessionBytes(for: address) else { return }
        let record = try SessionRecord(bytes: bytes)
        record.archiveCurrentState()
        try storeSession(record, for: address, context: NullContext())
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
    private func recordBytes(sql: String, arguments: StatementArguments) throws -> Data? {
        try database.queue.write { db in try Data.fetchOne(db, sql: sql, arguments: arguments) }
    }

    private func sessionBytes(for address: ProtocolAddress) throws -> Data? {
        try recordBytes(
            sql: "SELECT record FROM sessions WHERE address = ? AND device_id = ?",
            arguments: [address.name, address.deviceId]
        )
    }
}

// MARK: IdentityKeyStore

extension MsgrSignalProtocolStore: IdentityKeyStore {
    public func identityKeyPair(context _: StoreContext) throws -> IdentityKeyPair {
        guard let bytes = try? keychain.get(.identityKeyPair),
              let pair = try? IdentityKeyPair(bytes: bytes)
        else { throw MsgrStorageError.identityMissing }
        return pair
    }

    public func localRegistrationId(context _: StoreContext) throws -> UInt32 {
        guard let bytes = try? keychain.get(.registrationId),
              let text = String(bytes: bytes, encoding: .utf8),
              let registrationId = UInt32(text)
        else { throw MsgrStorageError.identityMissing }
        return registrationId
    }

    public func saveIdentity(
        _ identity: IdentityKey,
        for address: ProtocolAddress,
        context _: StoreContext
    ) throws -> IdentityChange {
        let name = address.name
        let deviceId = address.deviceId
        let newKey = identity.serialize()
        return try database.queue.write { db in
            let existing = try Data.fetchOne(
                db,
                sql: "SELECT identity_key FROM identity_keys WHERE address = ? AND device_id = ?",
                arguments: [name, deviceId]
            )
            guard let existing else {
                try db.execute(
                    sql: "INSERT INTO identity_keys (address, device_id, identity_key, trust) VALUES (?, ?, ?, ?)",
                    arguments: [name, deviceId, newKey, IdentityTrust.trustedOnFirstUse.rawValue]
                )
                return .newOrUnchanged
            }
            guard existing != newKey else { return .newOrUnchanged }
            try db.execute(
                sql: "UPDATE identity_keys SET identity_key = ?, trust = ? WHERE address = ? AND device_id = ?",
                arguments: [newKey, IdentityTrust.changedUnverified.rawValue, name, deviceId]
            )
            return .replacedExisting
        }
    }

    public func isTrustedIdentity(
        _ identity: IdentityKey,
        for address: ProtocolAddress,
        direction: Direction,
        context _: StoreContext
    ) throws -> Bool {
        if direction == .receiving {
            return true
        }
        let name = address.name
        let deviceId = address.deviceId
        let candidate = identity.serialize()
        return try database.queue.write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT identity_key, trust FROM identity_keys WHERE address = ? AND device_id = ?",
                arguments: [name, deviceId]
            ) else { return true }
            let stored: Data = row["identity_key"]
            guard stored == candidate else { return false }
            let trust: Int = row["trust"]
            return trust != IdentityTrust.changedUnverified.rawValue
        }
    }

    public func identity(for address: ProtocolAddress, context _: StoreContext) throws -> IdentityKey? {
        let bytes = try recordBytes(
            sql: "SELECT identity_key FROM identity_keys WHERE address = ? AND device_id = ?",
            arguments: [address.name, address.deviceId]
        )
        return try bytes.map { try IdentityKey(bytes: $0) }
    }
}

// MARK: PreKeyStore

extension MsgrSignalProtocolStore: PreKeyStore {
    public func loadPreKey(id: UInt32, context _: StoreContext) throws -> PreKeyRecord {
        guard let bytes = try recordBytes(sql: "SELECT record FROM pre_keys WHERE id = ?", arguments: [id]) else {
            throw SignalError.invalidKeyIdentifier("no prekey with this identifier")
        }
        return try PreKeyRecord(bytes: bytes)
    }

    public func storePreKey(_ record: PreKeyRecord, id: UInt32, context _: StoreContext) throws {
        let bytes = record.serialize()
        try database.queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO pre_keys (id, record) VALUES (?, ?)",
                arguments: [id, bytes]
            )
        }
    }

    public func removePreKey(id: UInt32, context _: StoreContext) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM pre_keys WHERE id = ?", arguments: [id])
        }
    }
}

// MARK: SignedPreKeyStore

extension MsgrSignalProtocolStore: SignedPreKeyStore {
    public func loadSignedPreKey(id: UInt32, context _: StoreContext) throws -> SignedPreKeyRecord {
        let bytes = try recordBytes(sql: "SELECT record FROM signed_pre_keys WHERE id = ?", arguments: [id])
        guard let bytes else {
            throw SignalError.invalidKeyIdentifier("no signed prekey with this identifier")
        }
        return try SignedPreKeyRecord(bytes: bytes)
    }

    public func storeSignedPreKey(_ record: SignedPreKeyRecord, id: UInt32, context _: StoreContext) throws {
        let bytes = record.serialize()
        let createdAt = Int64(clamping: record.timestamp)
        try database.queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO signed_pre_keys (id, record, created_at) VALUES (?, ?, ?)",
                arguments: [id, bytes, createdAt]
            )
        }
    }
}

// MARK: KyberPreKeyStore

extension MsgrSignalProtocolStore: KyberPreKeyStore {
    public func loadKyberPreKey(id: UInt32, context _: StoreContext) throws -> KyberPreKeyRecord {
        let bytes = try recordBytes(sql: "SELECT record FROM kyber_pre_keys WHERE id = ?", arguments: [id])
        guard let bytes else {
            throw SignalError.invalidKeyIdentifier("no kyber prekey with this identifier")
        }
        return try KyberPreKeyRecord(bytes: bytes)
    }

    /// Stores (or replaces) a Kyber prekey; a replaced record starts unused again.
    public func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context _: StoreContext) throws {
        let bytes = record.serialize()
        let createdAt = Int64(clamping: record.timestamp)
        try database.queue.write { db in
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
        context _: StoreContext
    ) throws {
        let baseKeyBytes = baseKey.serialize()
        let outcome: KyberUse = try database.queue.write { db in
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
    public func loadSession(for address: ProtocolAddress, context _: StoreContext) throws -> SessionRecord? {
        let bytes = try sessionBytes(for: address)
        return try bytes.map { try SessionRecord(bytes: $0) }
    }

    public func loadExistingSessions(
        for addresses: [ProtocolAddress],
        context _: StoreContext
    ) throws -> [SessionRecord] {
        try addresses.map { address in
            guard let bytes = try sessionBytes(for: address) else {
                throw SignalError.sessionNotFound("no session for a requested address")
            }
            return try SessionRecord(bytes: bytes)
        }
    }

    public func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context _: StoreContext) throws {
        let bytes = record.serialize()
        let name = address.name
        let deviceId = address.deviceId
        try database.queue.write { db in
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
        context _: StoreContext
    ) throws {
        let bytes = record.serialize()
        let name = sender.name
        let deviceId = sender.deviceId
        let distribution = distributionId.uuidString
        try database.queue.write { db in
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
        context _: StoreContext
    ) throws -> SenderKeyRecord? {
        let bytes = try recordBytes(
            sql: "SELECT record FROM sender_keys WHERE sender = ? AND device_id = ? AND distribution_id = ?",
            arguments: [sender.name, sender.deviceId, distributionId.uuidString]
        )
        return try bytes.map { try SenderKeyRecord(bytes: $0) }
    }
}
