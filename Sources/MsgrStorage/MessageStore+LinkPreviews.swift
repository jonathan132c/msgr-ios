import Foundation
import GRDB
import MsgrCore

/// A text's link-preview card as the protocol layer writes it with the text (MSGR-5.13-IOS): the https `url` (one of
/// the body's links, checked by the caller), the sanitized `title` / `description`, and an optional `thumbnail` — the
/// incoming pointer (`pending`, with its transport key) or the sender's own re-sealed copy (`stored`).
public struct NewLinkPreview: Equatable, Sendable {
    public let url: String
    public let title: String?
    public let description: String?
    public let thumbnail: NewAttachment?

    public init(url: String, title: String?, description: String?, thumbnail: NewAttachment?) {
        self.url = url
        self.title = title
        self.description = description
        self.thumbnail = thumbnail
    }
}

/// A link-preview card as the conversation screen draws it (MSGR-5.13-IOS): the persisted `url`, `title` and
/// `description`, and the thumbnail's row (where it is and in which state) — never a key, remote id or digest.
public struct LinkPreviewDescriptor: Equatable, Sendable {
    public let url: String
    public let title: String?
    public let description: String?
    /// The thumbnail's attachment row (`role = 'linkPreview'`), or nil when the card has none.
    public let thumbnail: AttachmentDescriptor?

    public init(url: String, title: String?, description: String?, thumbnail: AttachmentDescriptor?) {
        self.url = url
        self.title = title
        self.description = description
        self.thumbnail = thumbnail
    }
}

/// Link previews (MSGR-5.13-IOS) over `v14_link_previews`.
///
/// Invariants:
/// - A preview is written in the SAME transaction as its message (`insertOutgoingText`'s, `apply`'s), so neither is
///   ever stored without the other; it is deleted with the message (`ON DELETE CASCADE`).
/// - Its thumbnail is an ordinary `attachments` row with `role = 'linkPreview'` at `thumbnailPosition`: downloads,
///   per-file sealing, expiry, Delete for me, Report and the orphan sweep treat it like any file, but the screen's
///   attachment list, the chat-list summary and the notification preview read only `role = 'file'` rows.
public extension MessageStore {
    /// The attachment position a card's thumbnail is stored at (a text carries no other file).
    static let linkPreviewThumbnailPosition = 0

    /// The card of `messageID`, or nil when it has none.
    func linkPreview(messageID: String) throws(MsgrStorageError) -> LinkPreviewDescriptor? {
        try read { db in try Self.linkPreviews(db, messageIDs: [messageID])[messageID] }
    }
}

extension MessageStore {
    /// The role an ordinary file's row carries, and a card thumbnail's.
    static let fileRole = "file"
    static let linkPreviewRole = "linkPreview"

    /// Writes `preview` for `messageID` inside the caller's transaction: its thumbnail row first, then the card.
    static func insertLinkPreview(_ db: Database, messageID: String, _ preview: NewLinkPreview) throws {
        var position: Int?
        if let thumbnail = preview.thumbnail {
            try insertAttachments(
                db,
                messageID: messageID,
                [thumbnail],
                role: linkPreviewRole,
                firstPosition: linkPreviewThumbnailPosition
            )
            position = linkPreviewThumbnailPosition
        }
        try db.execute(
            sql: """
            INSERT INTO link_previews (message_id, url, title, description, thumbnail_position)
            VALUES (?, ?, ?, ?, ?)
            """,
            arguments: [messageID, preview.url, preview.title, preview.description, position]
        )
    }

    /// The cards of `messageIDs`, by message id, each with its thumbnail's descriptor.
    static func linkPreviews(_ db: Database, messageIDs: [String]) throws -> [String: LinkPreviewDescriptor] {
        guard !messageIDs.isEmpty else { return [:] }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT p.message_id, p.url, p.title, p.description, a.position, a.content_type, a.file_name, a.size,
                a.width, a.height, a.state
            FROM link_previews p
            LEFT JOIN attachments a
                ON a.message_id = p.message_id AND a.position = p.thumbnail_position AND a.role = '\(linkPreviewRole)'
            WHERE p.message_id IN (\(placeholders(messageIDs.count)))
            """,
            arguments: StatementArguments(messageIDs)
        )
        var byMessage: [String: LinkPreviewDescriptor] = [:]
        for row in rows {
            var thumbnail: AttachmentDescriptor?
            if let position: Int = row["position"] {
                guard let state = AttachmentState(rawValue: row["state"]) else { throw MsgrStorageError.corruptRecord }
                thumbnail = AttachmentDescriptor(
                    position: position,
                    contentType: row["content_type"],
                    fileName: row["file_name"],
                    size: row["size"],
                    durationMs: nil,
                    width: row["width"],
                    height: row["height"],
                    viewOnce: false,
                    state: state,
                    waveform: nil
                )
            }
            byMessage[row["message_id"]] = LinkPreviewDescriptor(
                url: row["url"],
                title: row["title"],
                description: row["description"],
                thumbnail: thumbnail
            )
        }
        return byMessage
    }
}

extension MessageStore {
    static func invalidateLinkPreview(
        _ db: Database, messageID: String, body: String, files: any AttachmentFileRemoving
    ) throws {
        guard let url = try String.fetchOne(
                  db,
                  sql: "SELECT url FROM link_previews WHERE message_id = ?",
                  arguments: [messageID]
              ),
              !LinkPreviewRules.previewURLMatchesBody(url: url, body: body) else { return }
        let fileIDs = try String.fetchAll(
            db,
            sql: "SELECT local_file FROM attachments WHERE message_id = ? AND role = ? AND local_file IS NOT NULL",
            arguments: [messageID, linkPreviewRole]
        )
        try db.execute(sql: "DELETE FROM link_previews WHERE message_id = ?", arguments: [messageID])
        try db.execute(
            sql: "DELETE FROM attachments WHERE message_id = ? AND role = ?",
            arguments: [messageID, linkPreviewRole]
        )
        if !fileIDs.isEmpty {
            db.afterNextTransaction(onCommit: { _ in
                files.removeAttachmentFiles(messageID: messageID, fileIDs: fileIDs)
            })
        }
    }
}
