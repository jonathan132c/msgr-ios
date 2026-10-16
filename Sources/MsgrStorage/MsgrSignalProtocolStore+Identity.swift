import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity

/// Keychain-backed identity reads for the IdentityKeyStore conformance (the conformance itself, with the trust and
/// safety-number-change rules the type's documentation states, follows below).
public extension MsgrSignalProtocolStore {
    func identityKeyPair(context _: StoreContext) throws -> IdentityKeyPair {
        let storedBytes: Data?
        do {
            storedBytes = try keychain.get(.identityKeyPair)
        } catch {
            throw MsgrStorageError.keychainUnavailable
        }
        guard let bytes = storedBytes,
              let pair = try? IdentityKeyPair(bytes: bytes)
        else { throw MsgrStorageError.identityMissing }
        return pair
    }

    func localRegistrationId(context _: StoreContext) throws -> UInt32 {
        guard let bytes = try? keychain.get(.registrationId),
              let text = String(bytes: bytes, encoding: .utf8),
              let registrationId = UInt32(text)
        else { throw MsgrStorageError.identityMissing }
        return registrationId
    }
}

// MARK: IdentityKeyStore

extension MsgrSignalProtocolStore: IdentityKeyStore {
    public func saveIdentity(
        _ identity: IdentityKey,
        for address: ProtocolAddress,
        context: StoreContext
    ) throws -> IdentityChange {
        let name = address.name
        let deviceId = address.deviceId
        let newKey = identity.serialize()
        let changedAt = Int64((now().timeIntervalSince1970 * 1000).rounded())
        return try database.withProtocolDatabase(context: context) { db in
            let existing = try Data.fetchOne(
                db,
                sql: "SELECT identity_key FROM identity_keys WHERE address = ? AND device_id = ?",
                arguments: [name, deviceId]
            )
            guard let existing else {
                let siblingVerified = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS (
                        SELECT 1 FROM identity_keys
                        WHERE address = ? AND device_id != ? AND identity_key = ? AND trust = ?
                    )
                    """,
                    arguments: [name, deviceId, newKey, IdentityTrust.verified.rawValue]
                ) ?? false
                let trust: IdentityTrust = siblingVerified ? .verified : .trustedOnFirstUse
                try db.execute(
                    sql: "INSERT INTO identity_keys (address, device_id, identity_key, trust) VALUES (?, ?, ?, ?)",
                    arguments: [name, deviceId, newKey, trust.rawValue]
                )
                return .newOrUnchanged
            }
            guard existing != newKey else { return .newOrUnchanged }
            try Self.replaceIdentity(name: name, deviceId: deviceId, key: newKey, changedAt: changedAt, db: db)
            return .replacedExisting
        }
    }

    public func isTrustedIdentity(
        _ identity: IdentityKey,
        for address: ProtocolAddress,
        direction: Direction,
        context: StoreContext
    ) throws -> Bool {
        if direction == .receiving {
            return true
        }
        let name = address.name
        let deviceId = address.deviceId
        let candidate = identity.serialize()
        return try database.withProtocolDatabase(context: context) { db in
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

    public func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        let bytes = try recordBytes(
            sql: "SELECT identity_key FROM identity_keys WHERE address = ? AND device_id = ?",
            arguments: [address.name, address.deviceId],
            context: context
        )
        return try bytes.map { try IdentityKey(bytes: $0) }
    }

    /// Replaces `name`/`deviceId`'s key with `key` as `changedUnverified` and, unless another device row of `name`
    /// already holds `key` (its change was already noticed), inserts the body-less incoming `identityChanged` system
    /// row into `name`'s direct conversation, when one exists, at `changedAt`. Runs inside `saveIdentity`'s
    /// transaction; the unread count is not touched.
    private static func replaceIdentity(
        name: String,
        deviceId: UInt32,
        key: Data,
        changedAt: Int64,
        db: Database
    ) throws {
        let alreadyNoticed = try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS (SELECT 1 FROM identity_keys WHERE address = ? AND device_id != ? AND identity_key = ?)
            """,
            arguments: [name, deviceId, key]
        ) ?? false
        try db.execute(
            sql: "UPDATE identity_keys SET identity_key = ?, trust = ? WHERE address = ? AND device_id = ?",
            arguments: [key, IdentityTrust.changedUnverified.rawValue, name, deviceId]
        )
        guard !alreadyNoticed, let conversationID = try MessageStore.directConversation(db, of: name) else { return }
        try MessageStore.insert(
            db,
            NewMessage(
                id: UUID().uuidString.lowercased(),
                conversationID: conversationID,
                timestamp: changedAt,
                body: nil,
                kind: .system,
                senderAci: name,
                direction: .incoming,
                systemType: .identityChanged
            )
        )
    }
}
