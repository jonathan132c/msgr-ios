import Foundation
import GRDB

/// Display-only metadata for the foreground banner. No peer identity or key crosses into the view.
public struct InAppBannerMessage: Equatable, Sendable {
    public let messageID: String
    public let conversationID: String
    public let title: String?
    public let avatar: Data?
    public let preview: String?
    public let isMuted: Bool
    public let isGroup: Bool
    public let mentionsSelf: Bool
    public let extensionNotified: Bool
    /// MSGR-19.5-IOS: a peer's reaction to this account's message; `preview` is then its "<name> liked / disliked /
    /// loves / reacted to your message" body, which carries no message text and is shown whatever the preview setting
    /// says.
    public let isReaction: Bool
    /// MSGR-11.277-IOS: the sender's stored "allows screenshots" flag (`peer_profiles.screenshots_allowed`) for a
    /// direct conversation; always false for a group or Note to Self. The banner's avatar draws the dot from it.
    public let screenshotsAllowed: Bool

    public init(
        messageID: String, conversationID: String, title: String?, avatar: Data? = nil,
        preview: String? = nil, isMuted: Bool = false, isGroup: Bool = false,
        mentionsSelf: Bool = false, extensionNotified: Bool = false, isReaction: Bool = false,
        screenshotsAllowed: Bool = false
    ) {
        self.screenshotsAllowed = screenshotsAllowed
        self.isReaction = isReaction
        self.messageID = messageID
        self.conversationID = conversationID
        self.title = title
        self.avatar = avatar
        self.preview = preview
        self.isMuted = isMuted
        self.isGroup = isGroup
        self.mentionsSelf = mentionsSelf
        self.extensionNotified = extensionNotified
    }
}

public extension MessageStore {
    /// Reads only a committed incoming row. With previews off, its body is read solely INSIDE storage when a
    /// muted group's mention eligibility needs it; only the boolean escapes. No media download or profile fetch.
    func inAppBannerMessage(
        messageID: String, localAci: String, previewsOn: Bool
    ) throws(MsgrStorageError) -> InAppBannerMessage? {
        try read { db in
            guard let row = try Row.fetchOne(db, sql: """
            SELECT c.id, c.title, c.kind, c.muted,
                (SELECT p.avatar FROM peer_profiles p
                 WHERE c.kind = 'direct' AND p.aci = c.recipient_aci) AS avatar,
                (SELECT p.screenshots_allowed FROM peer_profiles p
                 WHERE c.kind = 'direct' AND p.aci = c.recipient_aci) AS screenshots_allowed,
                EXISTS (SELECT 1 FROM extension_notified e WHERE e.message_id = m.id) AS notified
            FROM messages m JOIN conversations c ON c.id = m.conversation_id
            WHERE m.id = ? AND m.direction = 'incoming' AND c.blocked = 0
                AND NOT \(Self.screenshotLockedSQL)
            """, arguments: [messageID]) else { return nil }
            let conversationID: String = row["id"]
            let isGroup = (row["kind"] as String) == "group"
            let muted: Bool = row["muted"]
            var mentionsSelf = false
            if muted, isGroup {
                // Same name precedence and matching rule as GroupStore.info / LiveConversationMessaging.mentions.
                let ownRow = try Row.fetchOne(db, sql: """
                SELECT COALESCE(
                    (SELECT NULLIF(TRIM(d.title), '') FROM conversations d
                     WHERE d.kind = 'direct' AND d.recipient_aci = gm.aci),
                    NULLIF(TRIM(gm.display_name), '')
                ) AS name FROM group_members gm JOIN groups g ON g.id = gm.group_id
                WHERE g.conversation_id = ? AND gm.aci = ? AND gm.role != 'pending'
                """, arguments: [conversationID, localAci.lowercased()])
                let rosterName: String? = ownRow?["name"]
                // A pending or absent own roster row never matches; the profile name is only the roster's fallback.
                let needsFallback = ownRow != nil && rosterName == nil
                let fallback = needsFallback ? try PeerProfileStore.displayName(db, aci: localAci.lowercased()) : nil
                if let own = rosterName ?? fallback, !own.isEmpty {
                    let body = try String.fetchOne(db, sql: """
                    SELECT body FROM messages WHERE id = ? AND kind = 'text'
                    """, arguments: [messageID])
                    mentionsSelf = body?.localizedCaseInsensitiveContains("@\(own)") == true
                }
            }
            // Share the notification preview exclusions; do not fetch bodies when previews are disabled.
            let preview = previewsOn ? try Self.inAppPreview(db, messageID: messageID) : nil
            return InAppBannerMessage(
                messageID: messageID, conversationID: conversationID, title: row["title"], avatar: row["avatar"],
                preview: preview, isMuted: muted, isGroup: isGroup, mentionsSelf: mentionsSelf,
                extensionNotified: row["notified"],
                screenshotsAllowed: !isGroup && (row["screenshots_allowed"] as Bool? ?? false)
            )
        }
    }

    internal static func inAppPreview(_ db: Database, messageID: String) throws -> String? {
        let body = try String.fetchOne(db, sql: """
        SELECT m.body FROM messages m
        WHERE m.id = ? AND m.kind = 'text' AND m.direction = 'incoming'
            AND NOT EXISTS (SELECT 1 FROM attachments a WHERE a.message_id = m.id AND a.role = 'file')
        """, arguments: [messageID])
        guard let text = body?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
