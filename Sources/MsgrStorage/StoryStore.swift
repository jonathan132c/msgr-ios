import Foundation
import GRDB
import LibSignalClient
import MsgrCore

/// Encrypted stories. Receipt, authorization, persisted preference and guid share the protocol transaction.
/// No observer, network request, file deletion or diagnostic runs inside that transaction.
public final class StoryStore: Sendable {
    let database: MsgrDatabase
    let attachmentFiles: any AttachmentFileRemoving
    let now: @Sendable () -> Int64
    let observationQueue = DispatchQueue(label: "msgr.storage.story-observation")

    public init(
        database: MsgrDatabase,
        attachmentFiles: any AttachmentFileRemoving = NoAttachmentFiles(),
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.database = database
        self.attachmentFiles = attachmentFiles
        self.now = now
    }

    /// Nil means stored; a reason means guid-only. Database failures throw and roll back the decrypt too.
    public func receive(
        _ story: NewStory?, authorAci: String, guid: String, receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> StoryDiscardReason? {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                if try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM processed_envelopes WHERE guid = ?)",
                    arguments: [guid]
                ) == true {
                    return .duplicate
                }
                let result = try Self.insert(story, authorAci: authorAci, receivedAt: receivedAt, db: db)
                try db.execute(
                    sql: "INSERT INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                    arguments: [guid, receivedAt]
                )
                return result
            }
        } catch {
            throw .writeFailed
        }
    }

    private static func insert(
        _ story: NewStory?, authorAci: String, receivedAt: Int64, db: Database
    ) throws -> StoryDiscardReason? {
        guard try Bool.fetchOne(db, sql: "SELECT stories FROM preferences WHERE id = 1") == true else {
            return .disabled
        }
        guard let story, isValid(story),
              let expiry = StoryRules.expiry(timestamp: story.timestamp, receivedAt: receivedAt)
        else { return .malformed }
        guard let aci = UUID(uuidString: authorAci)?.uuidString.lowercased(),
              try authorized(aci: aci, groupId: story.groupId, db: db) else { return .unauthorized }
        guard expiry > receivedAt else { return .expired }
        // The composite key is a second deduplication boundary. A new guid must never overwrite content/viewed state.
        let exists = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM stories WHERE authorAci = ? AND timestamp = ?)",
            arguments: [aci, story.timestamp]
        ) ?? false
        guard !exists else { return .duplicate }
        try db.execute(sql: """
        INSERT INTO stories (authorAci, timestamp, groupId, body, background, font, attachmentJSON,
                             caption, linkURL, receivedAt, expiresAt, viewed)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
        """, arguments: [
            aci,
            story.timestamp,
            story.groupId,
            story.body,
            story.background,
            story.font,
            story.attachmentJSON,
            story.caption,
            story.linkURL,
            receivedAt,
            expiry,
        ])
        return nil
    }

    private static func isValid(_ story: NewStory) -> Bool {
        if let group = story.groupId, UUID(uuidString: group) == nil {
            return false
        }
        if let link = story.linkURL, !StoryRules.isSecureLink(link) {
            return false
        }
        if story.attachmentJSON != nil {
            return story.body == nil && story.background == nil && story.font == nil
        }
        guard story.body != nil, let background = story.background, let font = story.font else { return false }
        return StoryRules.backgrounds.contains(background) && StoryRules.fonts.contains(font)
    }

    private static func authorized(aci: String, groupId: String?, db: Database) throws -> Bool {
        // A blocked peer is never admitted through group membership either.
        let blocked = try Bool.fetchOne(db, sql: """
        SELECT EXISTS(SELECT 1 FROM conversations WHERE kind = 'direct' AND recipient_aci = ? AND blocked = 1)
        """, arguments: [aci]) ?? false
        guard !blocked else { return false }
        if let groupId {
            // A direct acceptance cannot authorize a document naming a group. Placeholder rosters are untrusted.
            return try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM groups g JOIN group_members m ON m.group_id = g.id
                WHERE g.id = ? AND g.membership = 'member' AND g.server_confirmed = 1
                    AND m.aci = ? AND m.role IN ('admin', 'member'))
            """, arguments: [groupId, aci]) ?? false
        }
        return try Bool.fetchOne(db, sql: """
        SELECT EXISTS(SELECT 1 FROM conversations WHERE kind = 'direct' AND recipient_aci = ?
            AND request_state = 'accepted' AND blocked = 0)
        """, arguments: [aci]) ?? false
    }

    /// Pointer-only records for a later viewer/local maintenance; the list consumes `snapshot` instead.
    public func records() throws(MsgrStorageError) -> [StoryRecord] {
        try read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM stories ORDER BY timestamp, authorAci").map { row in
                StoryRecord(authorAci: row["authorAci"], content: NewStory(
                    timestamp: row["timestamp"], groupId: row["groupId"], body: row["body"],
                    background: row["background"], font: row["font"], attachmentJSON: row["attachmentJSON"],
                    caption: row["caption"], linkURL: row["linkURL"]
                ), receivedAt: row["receivedAt"], expiresAt: row["expiresAt"], viewed: row["viewed"])
            }
        }
    }

    func read<T>(_ body: (Database) throws -> T) throws(MsgrStorageError) -> T {
        do { return try database.queue.read(body) } catch { throw .readFailed }
    }
}

public extension MessageStore {
    /// Stories use the same encrypted database and transaction context as this message pipeline.
    var storyStore: StoryStore {
        StoryStore(database: database, attachmentFiles: attachmentFiles)
    }
}
