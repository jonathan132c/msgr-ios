import Foundation
import GRDB
import LibSignalClient

/// A snapshot of the one `prekey_state` row: the prekey lifecycle's persisted progress (MSGR-4.4-IOS).
///
/// Invariants:
/// - `nextKeyId` is ONE counter shared by every key kind (one-time EC, Kyber, signed) and only ever increases.
///   `MsgrSignalProtocolStore.reserveIds` advances it and commits BEFORE a key is generated, so a process killed
///   between generation and upload can never hand the same id out again, and every id of a later batch is greater
///   than every id of an earlier one.
/// - `current*` name the signed prekey and last-resort Kyber record the device publishes now; `uploaded*` name the
///   ones the server last acknowledged. While they differ, the next run re-uploads.
/// - `identityKey` is the serialized identity public key the state belongs to; a different Keychain identity
///   (re-registration) resets everything except the counters (`resetForNewIdentity`).
/// - Timestamps are millisecond-epoch, nil until first set.
public struct PreKeyState: Equatable, Sendable {
    public var nextKeyId: UInt32
    public var currentSignedPreKeyId: UInt32?
    public var currentLastResortKyberId: UInt32?
    public var uploadedSignedPreKeyId: UInt32?
    public var uploadedLastResortKyberId: UInt32?
    public var identityKey: Data?
    public var initialUploadAt: Int64?
    public var lastRotationAt: Int64?
    public var lastCountCheckAt: Int64?

    /// Whether the server acknowledged this identity's first full upload.
    public var initialUploadDone: Bool {
        initialUploadAt != nil
    }
}

/// Ids reserved by one `reserveIds` call: each range is already consumed in `prekey_state`, used or not.
public struct PreKeyIdReservation: Equatable, Sendable {
    public let preKeys: Range<UInt32>
    public let kyberPreKeys: Range<UInt32>
    public let signedPreKeys: Range<UInt32>
}

// MARK: - Prekey lifecycle

public extension MsgrSignalProtocolStore {
    /// The largest key id the server accepts (its key_id columns are Postgres `integer`).
    static let maxPreKeyId = UInt32(Int32.max)

    /// The current `prekey_state` row.
    func preKeyState() throws -> PreKeyState {
        try database.queue.write { db in try Self.readState(db) }
    }

    /// Reserves `preKeys` one-time EC ids, then `kyberPreKeys` Kyber ids, then `signedPreKeys` signed ids — consecutive
    /// ranges of the one shared counter — advancing and committing it before returning. Throws
    /// `.preKeyIdSpaceExhausted` (reserving nothing) rather than pass `maxPreKeyId`.
    func reserveIds(preKeys: Int, kyberPreKeys: Int, signedPreKeys: Int) throws -> PreKeyIdReservation {
        precondition(preKeys >= 0 && kyberPreKeys >= 0 && signedPreKeys >= 0, "a reservation count is negative")
        return try database.queue.write { db in
            let state = try Self.readState(db)
            let preKeyRange = try Self.range(from: Int64(state.nextKeyId), count: preKeys)
            let kyberRange = try Self.range(from: Int64(preKeyRange.upperBound), count: kyberPreKeys)
            let signedRange = try Self.range(from: Int64(kyberRange.upperBound), count: signedPreKeys)
            try db.execute(
                sql: "UPDATE prekey_state SET next_key_id = ? WHERE id = 1",
                arguments: [Int64(signedRange.upperBound)]
            )
            return PreKeyIdReservation(preKeys: preKeyRange, kyberPreKeys: kyberRange, signedPreKeys: signedRange)
        }
    }

    /// Stores one generated batch in ONE transaction: every one-time EC and Kyber record, and — when given — the new
    /// signed prekey and last-resort Kyber record, which become current (`lastRotationAt` is the signed record's
    /// timestamp). `identityKey` is recorded as the identity the state belongs to.
    func storeGeneratedPreKeys(
        preKeys: [PreKeyRecord],
        kyberPreKeys: [KyberPreKeyRecord],
        signed: SignedPreKeyRecord?,
        lastResort: KyberPreKeyRecord?,
        identityKey: Data
    ) throws {
        // Serialized here, outside the write block: LibSignalClient is never called inside the queue.
        let preKeyRows = preKeys.map { (Int64($0.id), $0.serialize()) }
        let kyberRows = kyberPreKeys.map { (Int64($0.id), $0.serialize(), Int64(clamping: $0.timestamp)) }
        let signedRow = signed.map { (Int64($0.id), $0.serialize(), Int64(clamping: $0.timestamp)) }
        let lastResortRow = lastResort.map { (Int64($0.id), $0.serialize(), Int64(clamping: $0.timestamp)) }
        try database.queue.write { db in
            for (id, bytes) in preKeyRows {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO pre_keys (id, record) VALUES (?, ?)",
                    arguments: [id, bytes]
                )
            }
            for (id, bytes, createdAt) in kyberRows {
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO kyber_pre_keys (id, record, created_at, used, last_resort)
                    VALUES (?, ?, ?, 0, 0)
                    """,
                    arguments: [id, bytes, createdAt]
                )
            }
            if let signedRow {
                let (id, bytes, createdAt) = signedRow
                try db.execute(
                    sql: "INSERT OR REPLACE INTO signed_pre_keys (id, record, created_at) VALUES (?, ?, ?)",
                    arguments: [id, bytes, createdAt]
                )
                try db.execute(
                    sql: "UPDATE prekey_state SET current_signed_pre_key_id = ?, last_rotation_at = ? WHERE id = 1",
                    arguments: [id, createdAt]
                )
            }
            if let lastResortRow {
                let (id, bytes, createdAt) = lastResortRow
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO kyber_pre_keys (id, record, created_at, used, last_resort)
                    VALUES (?, ?, ?, 0, 1)
                    """,
                    arguments: [id, bytes, createdAt]
                )
                try db.execute(
                    sql: "UPDATE prekey_state SET current_last_resort_kyber_id = ? WHERE id = 1",
                    arguments: [id]
                )
            }
            try db.execute(sql: "UPDATE prekey_state SET identity_key = ? WHERE id = 1", arguments: [identityKey])
        }
    }

    /// The server acknowledged an upload carrying `signedPreKeyId` and `lastResortKyberId`; `initial` also records the
    /// identity's first full upload at `at` (ms epoch) when none is recorded yet.
    func markUploaded(
        signedPreKeyId: UInt32,
        lastResortKyberId: UInt32,
        initial: Bool,
        at: Int64
    ) throws {
        try database.queue.write { db in
            try db.execute(
                sql: """
                UPDATE prekey_state SET uploaded_signed_pre_key_id = ?, uploaded_last_resort_kyber_id = ? WHERE id = 1
                """,
                arguments: [Int64(signedPreKeyId), Int64(lastResortKyberId)]
            )
            if initial {
                try db.execute(
                    sql: "UPDATE prekey_state SET initial_upload_at = coalesce(initial_upload_at, ?) WHERE id = 1",
                    arguments: [at]
                )
            }
        }
    }

    /// `GET /keys/count` answered at `at` (ms epoch).
    func markCountChecked(at: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE prekey_state SET last_count_check_at = ? WHERE id = 1", arguments: [at])
        }
    }

    /// Deletes signed prekeys and last-resort Kyber records created before `cutoffMs` that are neither current nor the
    /// last uploaded (a sender may still hold a bundle naming the uploaded one), with their replay rows. One-time
    /// records are never pruned here. Returns the number of records deleted.
    @discardableResult
    func pruneStaleSignedAndLastResort(olderThan cutoffMs: Int64) throws -> Int {
        try database.queue.write { db in
            let state = try Self.readState(db)
            let keepSigned = [state.currentSignedPreKeyId, state.uploadedSignedPreKeyId]
                .compactMap { $0.map { Int64($0) } }
            let keepKyber = [state.currentLastResortKyberId, state.uploadedLastResortKyberId]
                .compactMap { $0.map { Int64($0) } }
            let staleSigned = try Int64.fetchAll(
                db,
                sql: "SELECT id FROM signed_pre_keys WHERE created_at < ?",
                arguments: [cutoffMs]
            ).filter { !keepSigned.contains($0) }
            let staleKyber = try Int64.fetchAll(
                db,
                sql: "SELECT id FROM kyber_pre_keys WHERE last_resort = 1 AND created_at < ?",
                arguments: [cutoffMs]
            ).filter { !keepKyber.contains($0) }
            for id in staleSigned {
                try db.execute(sql: "DELETE FROM signed_pre_keys WHERE id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM kyber_base_keys_seen WHERE signed_pre_key_id = ?", arguments: [id])
            }
            for id in staleKyber {
                try db.execute(sql: "DELETE FROM kyber_pre_keys WHERE id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM kyber_base_keys_seen WHERE kyber_id = ?", arguments: [id])
            }
            return staleSigned.count + staleKyber.count
        }
    }

    /// The Keychain holds a different identity than the state was built for (the device re-registered): forget the
    /// current / uploaded ids and every timestamp so the new identity uploads a full batch. The counters are kept —
    /// they never go down, so no id is ever reused across identities.
    func resetForNewIdentity(_ identityKey: Data) throws {
        try database.queue.write { db in
            try db.execute(
                sql: """
                UPDATE prekey_state SET
                    identity_key = ?,
                    current_signed_pre_key_id = NULL,
                    current_last_resort_kyber_id = NULL,
                    uploaded_signed_pre_key_id = NULL,
                    uploaded_last_resort_kyber_id = NULL,
                    initial_upload_at = NULL,
                    last_rotation_at = NULL,
                    last_count_check_at = NULL
                WHERE id = 1
                """,
                arguments: [identityKey]
            )
        }
    }

    private static func range(from next: Int64, count: Int) throws -> Range<UInt32> {
        // `next` is the first unused id; the last reserved id (next + count - 1) must stay within the server bound. The
        // counter itself may then sit at maxPreKeyId + 1, meaning "exhausted".
        let end = next + Int64(count)
        guard next >= 1, end - 1 <= Int64(maxPreKeyId), let lower = UInt32(exactly: next),
              let upper = UInt32(exactly: end)
        else { throw MsgrStorageError.preKeyIdSpaceExhausted }
        return lower ..< upper
    }

    private static func readState(_ db: Database) throws -> PreKeyState {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM prekey_state WHERE id = 1") else {
            throw MsgrStorageError.corruptRecord
        }
        func id(_ column: String) throws -> UInt32? {
            guard let value: Int64 = row[column] else { return nil }
            guard let id = UInt32(exactly: value) else { throw MsgrStorageError.corruptRecord }
            return id
        }
        func counter(_ column: String) throws -> UInt32 {
            guard let value = try id(column) else { throw MsgrStorageError.corruptRecord }
            return value
        }
        return try PreKeyState(
            nextKeyId: counter("next_key_id"),
            currentSignedPreKeyId: id("current_signed_pre_key_id"),
            currentLastResortKyberId: id("current_last_resort_kyber_id"),
            uploadedSignedPreKeyId: id("uploaded_signed_pre_key_id"),
            uploadedLastResortKyberId: id("uploaded_last_resort_kyber_id"),
            identityKey: row["identity_key"],
            initialUploadAt: row["initial_upload_at"],
            lastRotationAt: row["last_rotation_at"],
            lastCountCheckAt: row["last_count_check_at"]
        )
    }
}
