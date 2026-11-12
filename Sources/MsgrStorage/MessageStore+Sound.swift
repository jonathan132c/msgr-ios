import Foundation
import GRDB

/// MSGR-20.8-IOS: what the in-app incoming-message sound needs to know about one stored message — never its text, its
/// sender or its guid, only the three facts the eligibility rule reads. A conversation the user did not mute sounds;
/// a muted one stays silent, except a muted GROUP whose message mentions the current user.
public struct IncomingSoundContext: Equatable, Sendable {
    /// The conversation's Mute notifications flag (`conversations.muted`, v19).
    public let isMuted: Bool
    /// Whether the conversation is a group.
    public let isGroup: Bool
    /// Whether the message's body mentions this account's own group member name (`mentions(_:ownName:)`); always
    /// false outside a group.
    public let mentionsSelf: Bool

    public init(isMuted: Bool, isGroup: Bool, mentionsSelf: Bool) {
        self.isMuted = isMuted
        self.isGroup = isGroup
        self.mentionsSelf = mentionsSelf
    }

    /// Whether the message may sound while the app is active: an unmuted conversation, or a muted group that
    /// mentions the current user.
    public var isSoundEligible: Bool {
        !isMuted || (isGroup && mentionsSelf)
    }

    /// The ONE mention rule (the group screen's Mentions search uses it too): the body contains `@` + the own member
    /// name, case-insensitively. A blank name never matches.
    public static func mentions(_ body: String, ownName: String) -> Bool {
        let name = ownName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return body.localizedCaseInsensitiveContains("@\(name)")
    }
}

public extension MessageStore {
    /// The sound context of the INCOMING message `messageID`, or nil for an outgoing, gone or unknown one. `localAci`
    /// names this account's group member (its name resolved like a group roster row, `GroupStore.memberName`); nil
    /// means no mention can be recognised. One read transaction; nothing is written and nothing logs.
    func incomingSoundContext(messageID: String, localAci: String?) throws(MsgrStorageError) -> IncomingSoundContext? {
        try read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT c.muted, c.kind, m.body, g.id AS group_id
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                LEFT JOIN groups g ON g.conversation_id = c.id
                WHERE m.id = ? AND m.direction = 'incoming'
                """,
                arguments: [messageID]
            ) else { return nil }
            let isGroup = (row["kind"] as String?) == "group"
            let groupID: String? = isGroup ? row["group_id"] : nil
            let own = try groupID.flatMap { id in
                try localAci.flatMap { try GroupStore.memberName(db, groupID: id.lowercased(), aci: $0.lowercased()) }
            }
            let body: String? = row["body"]
            let mentionsSelf = own.map { IncomingSoundContext.mentions(body ?? "", ownName: $0) } ?? false
            return IncomingSoundContext(isMuted: row["muted"], isGroup: isGroup, mentionsSelf: mentionsSelf)
        }
    }
}
