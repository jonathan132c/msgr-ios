import Foundation
import GRDB

/// Per-contact verification (MSGR-2.7-IOS). A contact is one `name` (an aci, lowercased, as the protocol address
/// names it) with one `identity_keys` row per device; each method below reads or writes ALL of them in ONE write
/// transaction, so the badge, the send block and the Verify screen's toggle never see a half-applied change.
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

    /// The "Mark as verified" toggle: `true` marks every device row of `name` verified (which also lifts a pending
    /// change: the user compared the NEW safety number); `false` moves only the verified rows back to
    /// `trustedOnFirstUse`, leaving a pending change pending. A no-op when no key is stored.
    func setVerified(_ verified: Bool, forName name: String) throws {
        try database.queue.write { db in
            if verified {
                try db.execute(
                    sql: "UPDATE identity_keys SET trust = ? WHERE address = ?",
                    arguments: [IdentityTrust.verified.rawValue, name]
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
