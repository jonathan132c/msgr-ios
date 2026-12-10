import Foundation
import GRDB

/// One story as the full-screen viewer shows it (MSGR-23.12-IOS). `attachmentJSON` is the stored remote pointer; the
/// viewer hands it, unread, to the shell's media seam. No log representation.
public struct StoryViewerItem: Equatable, Sendable {
    public let authorAci: String
    public let timestamp: Int64
    public let body: String?
    public let background: String?
    public let font: String?
    public let attachmentJSON: String?
    public let caption: String?
    public let linkURL: String?
    public let expiresAt: Int64
    public var viewed: Bool
    /// The author's display name (MSGR-23.6-IOS: the reply field's "Reply to <First name>…"), as a group member's
    /// row names them (`GroupStore.memberName`); nil when none is known.
    public let authorName: String?
    /// A local post's identity and kind. Its photo bytes are read separately when playback reaches it.
    public let ownStoryID: String?
    public let ownKind: OwnStory.Kind?

    public init(
        authorAci: String, timestamp: Int64, body: String? = nil, background: String? = nil, font: String? = nil,
        attachmentJSON: String? = nil, caption: String? = nil, linkURL: String? = nil, expiresAt: Int64,
        viewed: Bool = false, authorName: String? = nil, ownStoryID: String? = nil, ownKind: OwnStory.Kind? = nil
    ) {
        self.authorName = authorName
        self.ownStoryID = ownStoryID
        self.ownKind = ownKind
        self.authorAci = authorAci
        self.timestamp = timestamp
        self.body = body
        self.background = background
        self.font = font
        self.attachmentJSON = attachmentJSON
        self.caption = caption
        self.linkURL = linkURL
        self.expiresAt = expiresAt
        self.viewed = viewed
    }
}

public extension StoryStore {
    /// The unexpired stories of one Stories-tab row, oldest first — `direct-<conversation id>` for one author's direct
    /// stories, `group-<conversation id>` for every member's stories in that group (`StoryListRow.id`). Unknown rows
    /// and a disabled Stories preference read empty. Viewed state is the existing `stories.viewed` column, written only
    /// by `markViewed`, so the viewer adds no stored format. MSGR-23.17-IOS: `ownRowID` reads the account's own
    /// unexpired stories, oldest first like any row (`ownViewerItems`).
    func viewerItems(rowID: String) throws(MsgrStorageError) -> [StoryViewerItem] {
        let now = now()
        return try read { db in
            if rowID == Self.ownRowID {
                return try Self.ownViewerItems(db, now: now)
            }
            let sql: String
            let handle: String
            if rowID.hasPrefix("direct-") {
                handle = String(rowID.dropFirst("direct-".count))
                sql = """
                SELECT s.* FROM stories s JOIN conversations c
                    ON c.kind = 'direct' AND c.recipient_aci = s.authorAci AND c.id = ?
                WHERE s.groupId IS NULL AND s.expiresAt > ? AND (SELECT stories FROM preferences WHERE id = 1) = 1
                ORDER BY s.timestamp, s.authorAci
                """
            } else if rowID.hasPrefix("group-") {
                handle = String(rowID.dropFirst("group-".count))
                sql = """
                SELECT s.* FROM stories s JOIN groups g ON g.id = s.groupId AND g.conversation_id = ?
                WHERE s.expiresAt > ? AND (SELECT stories FROM preferences WHERE id = 1) = 1
                ORDER BY s.timestamp, s.authorAci
                """
            } else {
                return []
            }
            // One name lookup per author (a row's stories share one or a few), not per story.
            var names: [String: String?] = [:]
            return try Row.fetchAll(db, sql: sql, arguments: [handle, now]).map { row in
                let groupID: String? = row["groupId"]
                let aci: String = row["authorAci"]
                let key = "\(groupID ?? "")|\(aci)"
                let name: String?
                if let known = names[key] {
                    name = known
                } else {
                    name = try GroupStore.memberName(db, groupID: groupID?.lowercased() ?? "", aci: aci)
                    names[key] = .some(name)
                }
                return Self.viewerItem(row, authorName: name)
            }
        }
    }

    /// The direct conversation with `authorAci`, if one exists — the viewer's Go to chat target. Never creates one.
    func directConversationID(authorAci: String) throws(MsgrStorageError) -> String? {
        let aci = authorAci.lowercased()
        return try read { db in
            try String.fetchOne(
                db, sql: "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = ?", arguments: [aci]
            )
        }
    }

    private static func viewerItem(_ row: Row, authorName: String?) -> StoryViewerItem {
        StoryViewerItem(
            authorAci: row["authorAci"], timestamp: row["timestamp"], body: row["body"],
            background: row["background"], font: row["font"], attachmentJSON: row["attachmentJSON"],
            caption: row["caption"], linkURL: row["linkURL"], expiresAt: row["expiresAt"], viewed: row["viewed"],
            authorName: authorName
        )
    }
}
