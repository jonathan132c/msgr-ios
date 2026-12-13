import Foundation
import GRDB

/// The pickers' screenshot warning (MSGR-33.7-IOS): a batched read of `peer_profiles.screenshots_allowed` for the
/// people a list offers, so Add members and Find contacts draw the dot from the same stored flag as every other
/// surface, without one query per person.
public extension PeerProfileStore {
    /// The lowercased acis among `acis` whose stored flag is true; a peer without a profile row, or whose flag opened
    /// to anything but `screenshotsAllowed: true`, is omitted. Reads only aci and the flag, in batches below SQLite's
    /// 999-variable limit, within one read transaction. An empty input performs no read; an invalid aci is
    /// `.invalidAci`.
    func screenshotsAllowedAcis(_ acis: [String]) throws(MsgrStorageError) -> Set<String> {
        var unique = Set<String>()
        for aci in acis {
            try unique.insert(Self.normalized(aci))
        }
        let normalized = unique.sorted()
        guard !normalized.isEmpty else { return [] }
        return try read { db in
            let batchSize = 500
            var flagged = Set<String>()
            for start in stride(from: 0, to: normalized.count, by: batchSize) {
                let batch = normalized[start ..< min(start + batchSize, normalized.count)]
                let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
                let rows = try String.fetchAll(
                    db,
                    sql: "SELECT aci FROM peer_profiles WHERE aci IN (\(marks)) AND screenshots_allowed = 1",
                    arguments: StatementArguments(batch)
                )
                flagged.formUnion(rows)
            }
            return flagged
        }
    }
}

extension PeerProfileStore {
    /// Writes the fetched flag ONLY when it changed, like `refreshTitle`: GRDB re-runs every observation reading
    /// `screenshots_allowed` (the chat list, Group info's roster, the Stories query) for any UPDATE that sets the
    /// column, whatever its value, so a fetch bringing the stored flag must not name it. Same key guard as the fetch.
    static func refreshScreenshotFlag(_ db: Database, aci: String, key: Data, allowed: Bool) throws {
        try db.execute(
            sql: """
            UPDATE peer_profiles SET screenshots_allowed = ?
            WHERE aci = ? AND profile_key = ? AND screenshots_allowed IS NOT ?
            """,
            arguments: [allowed, aci, key, allowed]
        )
    }
}
