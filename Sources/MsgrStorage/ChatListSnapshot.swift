import Foundation

/// What a conversation is. Mirrors the `conversations.kind` CHECK constraint (v2).
public enum ConversationKind: String, Equatable, Sendable {
    case direct
    case group
    case noteToSelf
}

/// What kind of row a message is. Mirrors the `messages.kind` CHECK constraint (v2).
public enum MessageKind: String, Equatable, Sendable {
    case text
    case system
}

/// Which conversations the chat list shows (MSGR-4.5-IOS).
///
/// Invariants: message requests are never listed (they are counted into `ChatListSnapshot.requestCount`);
/// `search` is matched locally, case-insensitively (ASCII), as a literal substring of the title, the latest message
/// body or the draft — `%`, `_` and `\` are escaped, so a search for `%` matches only a literal percent sign.
public struct ChatListQuery: Equatable, Sendable {
    /// Only conversations with `unread_count > 0`.
    public var unreadOnly: Bool
    /// Only conversations in this folder (`folders.id`); nil for every folder.
    public var folderID: String?
    /// The search text; blank (after trimming) means no search.
    public var search: String

    public init(unreadOnly: Bool = false, folderID: String? = nil, search: String = "") {
        self.unreadOnly = unreadOnly
        self.folderID = folderID
        self.search = search
    }
}

/// The tick a chat-list row shows when this account sent the conversation's newest message (MSGR-31.14-IOS): a
/// pending outgoing row (NULL status — still sending, or a failed send waiting for its retry) is `sending`, otherwise
/// the stored `MessageStatus`.
public enum ChatListTick: Equatable, Sendable {
    case sending
    case sent
    case delivered
    case read

    /// The tick for an outgoing row with `status` (nil = pending).
    ///
    /// MSGR-11.223-IOS review nit, declined: a failed send waiting for its retry also reads `sending` here, because
    /// nothing stored tells it apart — `MessageStatus` holds only sent / delivered / read, and NULL is by design the
    /// one retry state a failed upload leaves every picked chat in. Showing a failed tick needs a stored failure
    /// marker (a migration) plus a new tick case drawn and spoken by the chat row: new behavior, not this fast follow.
    public init(status: MessageStatus?) {
        switch status {
        case nil: self = .sending
        case .sent: self = .sent
        case .delivered: self = .delivered
        case .read: self = .read
        }
    }
}

/// One conversation as the chat list needs it. Deliberately carries no recipient aci or number: a row can never show
/// one because it never receives one.
public struct ChatListEntry: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: ConversationKind
    /// The display name; nil when unknown (a direct conversation opened by aci before a profile is fetched).
    public let title: String?
    public let unreadCount: Int
    public let pinned: Bool
    /// The `folders.id` the conversation is filed under, or nil.
    public let folderID: String?
    /// The newest message's timestamp, ms-epoch; nil before the first message.
    public let lastMessageAt: Int64?
    /// The newest message's plaintext body (read from the encrypted store), or nil.
    public let latestBody: String?
    /// The unsent composer text, or nil.
    public let draft: String?
    /// What the newest message carries when it has a file (MSGR-5.5-IOS): its first file's summary, else nil.
    public let latestAttachment: AttachmentSummary?
    /// Whether the peer's safety number was verified (MSGR-2.7-IOS): the same rule as
    /// `ConversationSnapshot.isVerified` — every stored device key of the peer is verified. Always false for groups
    /// and note to self.
    public let isVerified: Bool
    /// The peer's decrypted profile picture (MSGR-2.15-IOS): the JPEG of the last successful profile fetch, for a
    /// direct conversation only; nil when the peer has none, its key is not shared yet, or for groups and note to self.
    public let avatar: Data?
    /// The contact profile's Mute notifications (`conversations.muted`, v19): the chat list never shows typing for it
    /// (MSGR-22.4-IOS).
    public let isMuted: Bool
    /// The peer is blocked (`conversations.blocked`, MSGR-5.7-IOS): the chat list never shows typing for it.
    public let isBlocked: Bool
    /// The newest message's tick when this account sent it (MSGR-31.14-IOS); nil when it is incoming, a system row or
    /// there is none.
    public let outgoingTick: ChatListTick?
    /// MSGR-33.10-IOS: the OTHER side's screenshot requirement applies here (the peer's in a 1:1 chat, the group's flag
    /// in a group). While this device's Block screenshots is off the row is locked: it shows
    /// "Locked: screenshots allowed" instead of a preview (the view combines this with the device preference).
    public let screenshotRequirementApplies: Bool
    /// MSGR-33.7-IOS: the peer's published "allows screenshots" flag (`peer_profiles.screenshots_allowed`, v38) —
    /// true only for a direct conversation whose peer's last fetch opened a true flag; false for groups, Note to Self
    /// and everything unreadable. The row's avatar draws the warning dot from it.
    public let peerScreenshotsAllowed: Bool

    public init(
        id: String,
        kind: ConversationKind,
        title: String?,
        unreadCount: Int,
        pinned: Bool,
        folderID: String?,
        lastMessageAt: Int64?,
        latestBody: String?,
        draft: String?,
        latestAttachment: AttachmentSummary? = nil,
        isVerified: Bool = false,
        avatar: Data? = nil,
        isMuted: Bool = false,
        isBlocked: Bool = false,
        outgoingTick: ChatListTick? = nil,
        screenshotRequirementApplies: Bool = false,
        peerScreenshotsAllowed: Bool = false
    ) {
        self.peerScreenshotsAllowed = peerScreenshotsAllowed
        self.screenshotRequirementApplies = screenshotRequirementApplies
        self.outgoingTick = outgoingTick
        self.avatar = avatar
        self.isMuted = isMuted
        self.isBlocked = isBlocked
        self.id = id
        self.kind = kind
        self.title = title
        self.unreadCount = unreadCount
        self.pinned = pinned
        self.folderID = folderID
        self.lastMessageAt = lastMessageAt
        self.latestBody = latestBody
        self.draft = draft
        self.latestAttachment = latestAttachment
        self.isVerified = isVerified
    }
}

/// A user chat folder (Work, Family, …). Names are unique case-insensitively; `position` orders the chip row and the
/// Chat folders screen (MSGR-4.18-IOS), contiguous from 0 after any reorder.
public struct ChatFolder: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let position: Int
    /// How many listed conversations (accepted, so never a message request) are filed under the folder — exactly the
    /// rows its chip lists unfiltered (MSGR-4.18-IOS: the Chat folders screen's "6 chats").
    public let chatCount: Int

    public init(id: String, name: String, position: Int, chatCount: Int = 0) {
        self.id = id
        self.name = name
        self.position = position
        self.chatCount = chatCount
    }
}

/// Everything the chat list renders, read in ONE database read so the rows, folders and request count always agree.
/// `entries` are ordered pinned first, then newest `lastMessageAt` first (conversations without a message last), then
/// by id; `folders` by position.
public struct ChatListSnapshot: Equatable, Sendable {
    public let entries: [ChatListEntry]
    public let folders: [ChatFolder]
    /// How many conversations are pending message requests (never in `entries`).
    public let requestCount: Int
    /// How many conversations the UNFILTERED list shows (accepted ones, a message request never; Note to Self counted)
    /// — the iPad sidebar's All chats count (MSGR-32.12-IOS), read in the same transaction as `entries`.
    public let allChatsCount: Int
    /// How many of those have `unread_count > 0` — the sidebar's Unread count (MSGR-32.12-IOS).
    public let unreadChatsCount: Int

    public init(
        entries: [ChatListEntry],
        folders: [ChatFolder],
        requestCount: Int,
        allChatsCount: Int = 0,
        unreadChatsCount: Int = 0
    ) {
        self.entries = entries
        self.folders = folders
        self.requestCount = requestCount
        self.allChatsCount = allChatsCount
        self.unreadChatsCount = unreadChatsCount
    }
}

/// A conversation to insert (`ConversationStore.insertConversation`). The receive path and group creation build these;
/// so does the DEBUG chat-list fixture.
public struct NewConversation: Equatable, Sendable {
    public var id: String
    public var kind: ConversationKind
    public var title: String?
    /// The peer's aci, for a direct conversation; never shown in the list.
    public var recipientAci: String?
    public var unreadCount: Int
    public var pinned: Bool
    public var folderID: String?
    public var draft: String?
    /// A pending message request: counted, never listed.
    public var isMessageRequest: Bool
    /// The disappearing-message timer in seconds (MSGR-5.3-IOS); nil = the Privacy screen's default timer for new
    /// chats (`preferences.default_timer_seconds`), 0 = Off.
    public var timerSeconds: Int?

    public init(
        id: String,
        kind: ConversationKind,
        title: String?,
        recipientAci: String? = nil,
        unreadCount: Int = 0,
        pinned: Bool = false,
        folderID: String? = nil,
        draft: String? = nil,
        isMessageRequest: Bool = false,
        timerSeconds: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.recipientAci = recipientAci
        self.unreadCount = unreadCount
        self.pinned = pinned
        self.folderID = folderID
        self.draft = draft
        self.isMessageRequest = isMessageRequest
        self.timerSeconds = timerSeconds
    }
}

/// A message row to insert (`ConversationStore.insertMessage`). Inserting one moves its conversation's
/// `last_message_at` forward (the v4 `messages_bump_conversation` trigger). The v5 fields default to a received,
/// unacknowledged, unquoted row, so the chat-list writers are unchanged. `exclude_from_backup` is not a field: every
/// insert derives it from the conversation's timer and the message's own (`DisappearingTimer.excludesFromBackup`).
public struct NewMessage: Equatable, Sendable {
    public var id: String
    public var conversationID: String
    /// ms-epoch.
    public var timestamp: Int64
    /// The decrypted plaintext body, or nil (an attachment-only message).
    public var body: String?
    public var kind: MessageKind
    public var senderAci: String?
    /// Received or sent (v5).
    public var direction: MessageDirection
    /// See `MessageStatus`; nil = pending (outgoing) or not yet acknowledged (incoming).
    public var status: MessageStatus?
    /// The envelope guid it arrived in, or nil.
    public var guid: String?
    /// The quoted message's timestamp, author aci and text, or nil when it quotes nothing.
    public var quoteTimestamp: Int64?
    public var quoteAuthorAci: String?
    public var quoteText: String?
    /// Set on a system row: an unsupported content document, an undecryptable envelope or an identity change.
    public var systemType: SystemMessageType?
    /// The sender's disappearing-message timer the message carries (MSGR-5.3-IOS), or nil when it has none.
    public var expireTimerSeconds: Int?
    /// When the message disappears (ms-epoch), or nil: never, or (incoming) not read yet.
    public var expiresAt: Int64?

    public init(
        id: String,
        conversationID: String,
        timestamp: Int64,
        body: String?,
        kind: MessageKind = .text,
        senderAci: String? = nil,
        direction: MessageDirection = .incoming,
        status: MessageStatus? = nil,
        guid: String? = nil,
        quoteTimestamp: Int64? = nil,
        quoteAuthorAci: String? = nil,
        quoteText: String? = nil,
        systemType: SystemMessageType? = nil,
        expireTimerSeconds: Int? = nil,
        expiresAt: Int64? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.timestamp = timestamp
        self.body = body
        self.kind = kind
        self.senderAci = senderAci
        self.direction = direction
        self.status = status
        self.guid = guid
        self.quoteTimestamp = quoteTimestamp
        self.quoteAuthorAci = quoteAuthorAci
        self.quoteText = quoteText
        self.systemType = systemType
        self.expireTimerSeconds = expireTimerSeconds
        self.expiresAt = expiresAt
    }
}
