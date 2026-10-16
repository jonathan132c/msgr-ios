import Foundation
import GRDB

/// One contact-discovery match (MSGR-2.9-IOS): the number HASH the server matched and the aci it belongs to. The raw
/// number is not part of this type, so it can never be stored.
public struct DiscoveredMatch: Equatable, Hashable, Sendable {
    /// The base64 HMAC-SHA256 the server compared (`docs/discovery.md` on msgr-server).
    public let numberHash: String
    /// The matched account, lowercased.
    public let aci: String

    public init(numberHash: String, aci: String) {
        self.numberHash = numberHash
        self.aci = aci
    }
}

/// Contact discovery's local results over the encrypted database (the v9 `discovered_contacts` table).
///
/// Invariants:
/// - Only hashes and acis are stored: no raw number and no contact name is representable here.
/// - `replaceMatches` swaps the whole set in one transaction, so a reader never sees half a discovery run and a
///   contact who opted out (or left the address book) disappears on the next run.
/// - A match whose aci is not a UUID is dropped, never stored.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class DiscoveredContactStore: Sendable {
    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// Replaces every stored match with `matches`, stamped `now` (ms-epoch).
    public func replaceMatches(_ matches: [DiscoveredMatch], now: Int64) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try db.execute(sql: "DELETE FROM discovered_contacts")
                for match in matches {
                    guard let aci = UUID(uuidString: match.aci)?.uuidString.lowercased() else { continue }
                    try db.execute(
                        sql: """
                        INSERT INTO discovered_contacts (number_hash, aci, matched_at) VALUES (?, ?, ?)
                        ON CONFLICT (number_hash) DO UPDATE SET aci = excluded.aci, matched_at = excluded.matched_at
                        """,
                        arguments: [match.numberHash, aci, now]
                    )
                }
            }
        } catch {
            throw .writeFailed
        }
    }

    /// Every stored match, by hash.
    public func matches() throws(MsgrStorageError) -> [DiscoveredMatch] {
        do {
            return try database.queue.read { db in
                try Row.fetchAll(db, sql: "SELECT number_hash, aci FROM discovered_contacts ORDER BY number_hash")
                    .map { DiscoveredMatch(numberHash: $0["number_hash"], aci: $0["aci"]) }
            }
        } catch {
            throw .readFailed
        }
    }
}
