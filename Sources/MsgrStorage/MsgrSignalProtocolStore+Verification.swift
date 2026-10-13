import Foundation
import GRDB

/// Per-contact verification (MSGR-2.7-IOS). A contact is one `name` (an aci, lowercased, as the protocol address
/// names it) with one `identity_keys` row per device; each method below reads or writes that contact's rows in ONE
/// write transaction, so the badge, the send block and the Verify screen's toggle never see a half-applied change.
/// Marking verified writes only the rows holding the key the Verify screen displayed (`displayedIdentityKeySQL`).
extension MsgrSignalProtocolStore {
    /// The key the Verify screen's safety number is computed from: the contact's lowest-device-id `identity_keys` row
    /// (identity is per account). One parameter, the contact's `address`. `SafetyNumberStore` reads it and
    /// `setVerified(true, ...)` writes against it, so the displayed key and the verified key cannot drift apart.
    static let displayedIdentityKeySQL =
        "SELECT identity_key FROM identity_keys WHERE address = ? ORDER BY device_id LIMIT 1"
}

public extension MsgrSignalProtocolStore {
    /// The contact's aggregate trust: `.changedUnverified` when any device row is, else `.verified` when every row
    /// is, else `.trustedOnFirstUse`; nil when no key is stored for `name`.
    func contactTrust(forName name: String) throws -> IdentityTrust? {
        let raws = try database.queue.write { db in
            try Int.fetchAll(db, sql: "SELECT trust FROM identity_keys WHERE address = ?", arguments: [name])
        }
        guard !raws.isEmpty else { return nil }
        let trusts = try raws.map { raw in
            guard let trust = IdentityTrust(rawValue: raw) else { throw MsgrStorageError.corruptRecord }
            return trust
        }
        if trusts.contains(.changedUnverified) {
            return .changedUnverified
        }
        return trusts.allSatisfy { $0 == .verified } ? .verified : .trustedOnFirstUse
    }

    /// The "Mark as verified" toggle: `true` marks verified only the device rows of `name` holding the displayed
    /// (lowest-device-id) key, which lifts a pending change only on those rows (the user compared THAT safety number);
    /// a device with another or a changed key keeps the contact unverified (or blocked) until that key is accepted or
    /// compared. `false` moves only the verified rows back to `trustedOnFirstUse`, leaving a pending change pending.
    /// A no-op when no key is stored.
    func setVerified(_ verified: Bool, forName name: String) throws {
        try database.queue.write { db in
            if verified {
                try db.execute(
                    sql: """
                    UPDATE identity_keys SET trust = ?
                    WHERE address = ? AND identity_key = (\(Self.displayedIdentityKeySQL))
                    """,
                    arguments: [IdentityTrust.verified.rawValue, name, name]
                )
            } else {
                try db.execute(
                    sql: "UPDATE identity_keys SET trust = ? WHERE address = ? AND trust = ?",
                    arguments: [IdentityTrust.trustedOnFirstUse.rawValue, name, IdentityTrust.verified.rawValue]
                )
            }
        }
    }

    /// "Accept new safety number": every `changedUnverified` row of `name` becomes `trustedOnFirstUse`, so sending is
    /// allowed again. Accepting is NOT verifying — the contact gets no badge until the user compares safety numbers.
    /// A no-op when nothing is pending.
    func acceptIdentityChange(forName name: String) throws {
        try database.queue.write { db in
            try db.execute(
                sql: "UPDATE identity_keys SET trust = ? WHERE address = ? AND trust = ?",
                arguments: [
                    IdentityTrust.trustedOnFirstUse.rawValue,
                    name,
                    IdentityTrust.changedUnverified.rawValue,
                ]
            )
        }
    }
}
