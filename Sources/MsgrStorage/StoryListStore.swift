import Foundation
import GRDB

/// One custom list the story composer may post to (MSGR-23.16-IOS): its id, its name and how many people it holds.
/// Plain values only — no aci crosses into the composer.
public struct StoryListAudience: Equatable, Hashable, Sendable, Identifiable {
    /// The list's local id (a lowercased UUID).
    public let id: String
    public let name: String
    /// How many people the stored list names (the Send to row's "Custom list · N people").
    public let memberCount: Int

    public init(id: String, name: String, memberCount: Int) {
        self.id = id.lowercased()
        self.name = name
        self.memberCount = memberCount
    }
}

/// One person a custom list can hold (MSGR-23.16-IOS): the peer of an accepted, unblocked direct conversation — the
/// only people a story can reach. The aci stays inside the shell, which hands the list editor an opaque handle.
public struct StoryListPeer: Equatable, Sendable {
    /// Lowercased.
    public let aci: String
    /// The conversation's title (`DisplayNameRule`), or "Unknown" when no name is known.
    public let name: String

    public init(aci: String, name: String) {
        self.aci = aci.lowercased()
        self.name = name
    }
}

/// MSGR-23.16-IOS: the custom story lists of `v23_story_lists` — the `storyLists` stored format of
/// contracts/msgr-23-16-ios.yaml. Its ONE producer is `createList` (the list editor's Save); its consumers are the
/// composer's Send to listing (`lists`) and the send-time member resolution (`members`, then
/// `MessageStore.storyAudience(limitedTo:excludingAci:)`). Local only: nothing here is synced, sent or logged.
public struct StoryListStore: Sendable {
    let database: MsgrDatabase
    private let now: @Sendable () -> Int64

    public init(
        database: MsgrDatabase,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.database = database
        self.now = now
    }

    /// Every stored list, by name (case-insensitive, ties by id), with its member count. One read transaction.
    public func lists() throws(MsgrStorageError) -> [StoryListAudience] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT l.id, l.name,
                       (SELECT COUNT(*) FROM story_list_members m WHERE m.list_id = l.id) AS member_count
                FROM story_lists l
                ORDER BY l.name COLLATE NOCASE, l.id
                """
            ).map { row in
                StoryListAudience(id: row["id"], name: row["name"], memberCount: row["member_count"])
            }
        }
    }

    /// The stored members of `listID` (lowercased acis, ascending), or nil when no such list exists. Membership as
    /// STORED: who is still reachable is decided at send time by `MessageStore.storyAudience(limitedTo:excludingAci:)`.
    public func members(listID: String) throws(MsgrStorageError) -> [String]? {
        try read { db in
            let id = listID.lowercased()
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM story_lists WHERE id = ?", arguments: [id]) == true else {
                return nil
            }
            return try String.fetchAll(
                db, sql: "SELECT aci FROM story_list_members WHERE list_id = ? ORDER BY aci", arguments: [id]
            )
        }
    }

    /// Creates a list named `name` (trimmed) holding `acis` (lowercased, each once) in ONE write transaction and
    /// returns it. A blank name or no people is `.invalidStoryList`, a string that is not a UUID `.invalidAci`;
    /// either way nothing is written.
    @discardableResult
    public func createList(name: String, acis: [String]) throws(MsgrStorageError) -> StoryListAudience {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var members: [String] = []
        for aci in acis.map({ $0.lowercased() }) where !members.contains(aci) {
            guard UUID(uuidString: aci) != nil else { throw .invalidAci }
            members.append(aci)
        }
        guard !trimmed.isEmpty, !members.isEmpty else { throw .invalidStoryList }
        let id = UUID().uuidString.lowercased()
        let createdAt = now()
        try write { db in
            try db.execute(
                sql: "INSERT INTO story_lists (id, name, created_at) VALUES (?, ?, ?)",
                arguments: [id, trimmed, createdAt]
            )
            for aci in members {
                try db.execute(
                    sql: "INSERT INTO story_list_members (list_id, aci) VALUES (?, ?)", arguments: [id, aci]
                )
            }
        }
        return StoryListAudience(id: id, name: trimmed, memberCount: members.count)
    }

    /// The people a list can hold, by name: the peers of accepted, unblocked direct conversations (never a message
    /// request, a blocked peer, a group, Note to Self or `ownAci`), the same universe as `MessageStore.storyAudience`.
    public func peers(excludingAci ownAci: String) throws(MsgrStorageError) -> [StoryListPeer] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT recipient_aci, COALESCE(NULLIF(TRIM(MAX(title)), ''), 'Unknown') AS name FROM conversations
                WHERE kind = 'direct' AND request_state = 'accepted' AND blocked = 0
                    AND recipient_aci IS NOT NULL AND recipient_aci != ?
                GROUP BY recipient_aci
                ORDER BY name COLLATE NOCASE, recipient_aci
                """,
                arguments: [ownAci.lowercased()]
            ).map { row in StoryListPeer(aci: row["recipient_aci"], name: row["name"]) }
        }
    }

    private func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do {
            return try database.queue.read(body)
        } catch {
            throw .readFailed
        }
    }

    private func write(_ body: (Database) throws -> Void) throws(MsgrStorageError) {
        do {
            try database.queue.write(body)
        } catch {
            throw .writeFailed
        }
    }
}
