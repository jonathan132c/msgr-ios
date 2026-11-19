import GRDB

/// Add members' username search (MSGR-6.6-IOS): a batched, text-only projection of the remembered usernames, so the
/// candidate lists never read profile keys or avatar blobs and never run one query per peer.
public extension PeerProfileStore {
    /// Locally known usernames keyed by lowercased aci; peers without one are omitted. Reads only aci and username,
    /// never profile keys or avatar blobs. Duplicate acis are read once, in batches below SQLite's 999-variable limit,
    /// within one read transaction. An empty input performs no database read; an invalid aci is `.invalidAci`.
    func usernames(acis: [String]) throws(MsgrStorageError) -> [String: String] {
        var unique = Set<String>()
        for aci in acis {
            let normalizedAci = try Self.normalized(aci)
            unique.insert(normalizedAci)
        }
        let normalized = unique.sorted()
        guard !normalized.isEmpty else { return [:] }
        return try read { db in
            let batchSize = 500
            var usernames: [String: String] = [:]
            for start in stride(from: 0, to: normalized.count, by: batchSize) {
                let batch = normalized[start ..< min(start + batchSize, normalized.count)]
                let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT aci, username FROM peer_profiles
                    WHERE aci IN (\(marks)) AND username IS NOT NULL
                    """,
                    arguments: StatementArguments(batch)
                )
                for row in rows {
                    let aci: String = row["aci"]
                    let username: String = row["username"]
                    usernames[aci] = username
                }
            }
            return usernames
        }
    }
}
