import Foundation

/// Whether a message was received or sent. Mirrors the `messages.direction` CHECK constraint (v5).
public enum MessageDirection: String, Equatable, Sendable {
    case incoming
    case outgoing
}

/// How far a message has got. Mirrors the `messages.status` CHECK constraint (v2); NULL in the column (nil here) means
/// pending on an outgoing row and unacknowledged on an incoming one.
///
/// Invariant: status only moves forward, `sent < delivered < read`; a receipt never moves a row back.
public enum MessageStatus: String, Equatable, Sendable, Comparable {
    /// Outgoing only: the server accepted the batch.
    case sent
    /// Outgoing: the peer's device received it. Incoming: this device submitted its delivery receipt.
    case delivered
    /// Outgoing: the peer viewed it. Incoming: the user viewed it here.
    case read

    private var rank: Int {
        switch self {
        case .sent: 0
        case .delivered: 1
        case .read: 2
        }
    }

    public static func < (lhs: MessageStatus, rhs: MessageStatus) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// What a system row stands for, beyond its body text. Mirrors the `messages.system_type` CHECK constraint (v22).
public enum SystemMessageType: String, Equatable, Sendable {
    /// A content document of a kind (or version) this build cannot show; kept, never dropped.
    case unsupported
    /// An envelope LibSignalClient could not decrypt (MSGR-4.7-IOS): recorded and acked so it cannot block the
    /// queue; the row offers Reset secure session.
    case undecryptable
    /// The peer's identity key changed (MSGR-2.7-IOS): "Your safety number with X has changed". Inserted by
    /// `MsgrSignalProtocolStore.saveIdentity` in the same transaction that replaced the key.
    case identityChanged
    /// Content the receiver refused (MSGR-5.7-IOS): an edit from someone other than the original sender, or more than
    /// 24 h after the original. Recorded instead of silently ignored; the edited message is left as it was.
    case droppedContent
    /// A voice call from the peer that was never answered here (MSGR-8.8-IOS): stale on arrival or hung up while it
    /// rang. Inserted once per callId by `MessageStore.recordCall`, in the same transaction as its `call_history` row.
    case missedVoiceCall
    /// The same for a video call (MSGR-8.8-IOS).
    case missedVideoCall
    /// A reaction to a story (MSGR-23.6-IOS): incoming to this account's, outgoing to the peer's; body = the emoji.
    case storyReaction
}

/// Whether the user has let a conversation in (MSGR-5.7-IOS). Mirrors the `conversations.request_state` CHECK (v10).
///
/// A conversation an incoming envelope created from an aci with no conversation here is `.pending`: counted into the
/// chat list's request row, never listed, and no delivery / read receipt or typing indicator is sent to it until it
/// is accepted. Everything the user starts is `.accepted`.
public enum ConversationRequestState: String, Equatable, Sendable {
    case pending
    case accepted
}

/// The message a reaction or pin refers to, as the content document names it: its content timestamp and its author's
/// aci. In a 1:1 chat the author is either the sender of the reaction / pin (its own message) or this device.
public struct InteractionTarget: Equatable, Sendable {
    public let timestamp: Int64
    public let authorAci: String

    public init(timestamp: Int64, authorAci: String) {
        self.timestamp = timestamp
        self.authorAci = authorAci
    }
}

/// One emoji under a bubble: how many people reacted with it and whether one of them is this device's user. Carries no
/// aci.
public struct MessageReaction: Equatable, Sendable {
    public let emoji: String
    public let count: Int
    public let includesMine: Bool

    public init(emoji: String, count: Int, includesMine: Bool) {
        self.emoji = emoji
        self.count = count
        self.includesMine = includesMine
    }
}

/// The two receipt kinds a peer sends back.
public enum ReceiptType: String, Equatable, Sendable {
    case delivery
    case read
}

/// The quoted message an incoming or outgoing text refers to: its timestamp, its author's aci and its text. The aci
/// stays inside storage and the protocol layer; the UI only ever gets `QuotePreview`.
public struct QuoteReference: Equatable, Sendable {
    public let timestamp: Int64
    /// The quoted message's author; nil for a message this device sent (the sender fills in its own aci).
    public let authorAci: String?
    public let text: String?

    public init(timestamp: Int64, authorAci: String?, text: String?) {
        self.timestamp = timestamp
        self.authorAci = authorAci
        self.text = text
    }
}

/// One decrypted, parsed content document, as `MessageStore.apply` writes it.
public enum IncomingContent: Equatable, Sendable {
    /// A text message: its content timestamp (what receipts name), its body, the quote it carries, since
    /// MSGR-2.9-IOS the sender's 32-byte profile key when the document shared one (learned in the same transaction),
    /// and the sender's disappearing-message timer (MSGR-5.3-IOS; nil = none), whose countdown starts when this device
    /// reads it. MSGR-5.13-IOS: `linkPreview` is its card, already checked against the body by the caller and written
    /// in the same transaction (a thumbnail `pending` like an attachment's file).
    case text(
        timestamp: Int64,
        body: String,
        quote: QuoteReference?,
        profileKey: Data? = nil,
        expireTimerSeconds: Int? = nil,
        linkPreview: NewLinkPreview? = nil,
        story: InteractionTarget? = nil
    )
    /// An attachment message (MSGR-5.5-IOS): its content timestamp, its optional caption and its files, each still
    /// `pending` with the transport key and digest from the envelope (the download happens later, outside the apply),
    /// and the sender's disappearing-message timer (nil = none), whose countdown starts when this device reads it.
    case attachment(timestamp: Int64, body: String?, attachments: [NewAttachment], expireTimerSeconds: Int? = nil)
    /// A delivery or read receipt for the sender's view of OUR outgoing messages with these timestamps.
    case receipt(ReceiptType, timestamps: [Int64])
    /// The peer started (true) or stopped (false) typing.
    case typing(started: Bool)
    /// A document of an unknown kind or version; stored as an Unsupported system row at `timestamp`.
    case unsupported(timestamp: Int64)
    /// An envelope that failed to decrypt (MSGR-4.7-IOS); stored as an Undecryptable system row at the envelope's
    /// `timestamp`. Carries nothing of the ciphertext.
    case undecryptable(timestamp: Int64)
    /// The sender reacted to `target` with `emoji`, or took its reaction back (`remove`); `timestamp` is the
    /// reaction's own send time (MSGR-5.7-IOS).
    case reaction(target: InteractionTarget, emoji: String, remove: Bool, timestamp: Int64)
    /// The sender edited its own message at `targetTimestamp` to `body`; `timestamp` is the edit's own send time.
    case edit(targetTimestamp: Int64, body: String, timestamp: Int64)
    /// The sender pinned (or, with `unpin`, unpinned) `target`; `timestamp` is the pin's own send time.
    case pin(target: InteractionTarget, unpin: Bool, timestamp: Int64)
    /// MSGR-23.6-IOS: a reaction to THIS account's `story` (a Story reaction row); `.text`'s `story` is one replied to.
    case storyReaction(story: InteractionTarget, emoji: String, timestamp: Int64)
    /// The peer changed the conversation's disappearing-message timer (MSGR-5.3-IOS) at `timestamp`; 0 is Off.
    case timerUpdate(timestamp: Int64, expireTimerSeconds: Int)
    /// MSGR-6.3-IOS: a text sent to group `groupID` (the envelope's group tag), decrypted with the sender's sender key;
    /// stored in the group's conversation (created untitled when the group is not known yet).
    case groupText(groupID: String, timestamp: Int64, body: String, quote: QuoteReference?, expireTimerSeconds: Int?)
    /// MSGR-6.3-IOS: a member sent the group key (a 1:1 `groupKey` document) at `revision`. Applied when the group is
    /// unknown here or an unconfirmed placeholder, else only from an active member at a revision not older than the
    /// stored one; a different key rotates it (every sender key of the group is forgotten).
    case groupKey(groupID: String, key: Data, revision: Int)
    /// MSGR-6.3-IOS: the sender's sender-key distribution message for `groupID` was processed into the protocol store
    /// before the transaction; only the guid is recorded.
    case senderKeyDistribution(groupID: String)
    /// A text this account sent to `destinationAci` from another of its own devices (MSGR-7.3-IOS `sentSync`), stored
    /// as an OUTGOING row, status sent, in the conversation with `destinationAci`. The caller (`EnvelopeProcessor`)
    /// builds this only for an envelope from the account's OWN aci; from anyone else it is never applied.
    /// MSGR-5.13-IOS: `linkPreview` is the text's card without a thumbnail (the sending device keeps the image).
    case sentText(
        destinationAci: String,
        timestamp: Int64,
        body: String,
        quote: QuoteReference?,
        expireTimerSeconds: Int?,
        linkPreview: NewLinkPreview? = nil
    )
    /// An account-wide state change another device of this account made (MSGR-7.5-IOS, `AccountStateEvent`). Like
    /// `sentText`, the caller builds this only for an own-account, own-identity `sync` envelope.
    case accountState(AccountStateEvent)
}

/// What one `MessageStore.apply` did.
public enum IncomingApplyOutcome: Equatable, Sendable {
    /// The envelope guid was already processed; nothing was written.
    case duplicate
    /// A text was stored as message `messageID` in `conversationID`.
    case storedText(messageID: String, conversationID: String)
    /// An attachment message was stored as message `messageID` in `conversationID`, its files `pending` download.
    case storedAttachment(messageID: String, conversationID: String)
    /// An unsupported document was stored as system row `messageID`.
    case storedUnsupported(messageID: String)
    /// An envelope that failed to decrypt was stored as Undecryptable system row `messageID`.
    case storedUndecryptable(messageID: String)
    /// A receipt raised the status of `updated` outgoing rows (0 when none matched or all were already further on).
    case receiptApplied(updated: Int)
    /// The typing state of the sender's conversation was set or cleared.
    case typingApplied
    /// A reaction was set, replaced or removed on `messageID`; `notice` names one owed a notification (MSGR-19.5-IOS).
    case reactionApplied(messageID: String, notice: ReactionNotice? = nil)
    /// An edit replaced the body of `messageID` (the old body went into `message_edits`).
    case editApplied(messageID: String)
    /// A pin or unpin was applied to `messageID`.
    case pinApplied(messageID: String)
    /// Refused content (an edit from the wrong sender or past 24 h) was recorded as Dropped content system row
    /// `messageID`.
    case storedDroppedContent(messageID: String)
    /// The sender's conversation timer was set (MSGR-5.3-IOS) and its change stored as system row `messageID`.
    case timerApplied(messageID: String, conversationID: String)
    /// A group key was stored (or rotated) for `groupID` (MSGR-6.3-IOS).
    case groupKeyApplied(groupID: String)
    /// A sender-key distribution was recorded for `groupID` (MSGR-6.3-IOS).
    case senderKeyRecorded(groupID: String)
    /// A text sent from another of this account's devices was stored as outgoing message `messageID` (MSGR-7.3-IOS).
    case storedSentSync(messageID: String, conversationID: String)
    /// A reaction to this account's story was stored as Story reaction system row `messageID` (MSGR-23.6-IOS).
    case storedStoryReaction(messageID: String, conversationID: String)
    /// An account-state change from another of this account's devices won and was applied (MSGR-7.5-IOS); a change
    /// that lost to a newer one, or named nothing held here, is `.ignored` instead.
    case accountStateApplied
    /// The sender has no conversation here (or is not a UUID), or a reaction / pin names no message here, so a receipt,
    /// typing indicator, reaction or pin was only recorded; also an own-device `sync` envelope with nothing to apply.
    case ignored
}

/// One incoming text this device has not marked read: what a read receipt names.
public struct UnreadIncoming: Equatable, Sendable {
    public let id: String
    public let senderAci: String
    public let timestamp: Int64

    public init(id: String, senderAci: String, timestamp: Int64) {
        self.id = id
        self.senderAci = senderAci
        self.timestamp = timestamp
    }
}

/// Who wrote a quoted message, resolved inside storage so no aci reaches the UI.
public enum QuoteAuthor: String, Equatable, Sendable {
    /// This account: a message this device sent in this conversation has the quoted timestamp.
    case me
    /// The conversation's peer.
    case peer
    /// The quote claims an author that is neither the peer nor a message this device sent.
    case unknown
}

/// A quoted reply as the conversation screen shows it.
public struct QuotePreview: Equatable, Sendable {
    public let author: QuoteAuthor
    public let text: String?

    public init(author: QuoteAuthor, text: String?) {
        self.author = author
        self.text = text
    }
}

/// One row of the conversation screen. Carries no aci.
public struct ConversationMessage: Equatable, Sendable, Identifiable {
    public let id: String
    public let direction: MessageDirection
    public let kind: MessageKind
    public let systemType: SystemMessageType?
    /// ms-epoch.
    public let timestamp: Int64
    public let body: String?
    public let status: MessageStatus?
    public let quote: QuotePreview?
    /// When the body was last replaced by an accepted edit (ms-epoch), or nil when it never was (MSGR-5.7-IOS).
    public let editedAt: Int64?
    /// The reactions under the bubble, one per emoji, most reacted first (ties: the earliest reaction first).
    public let reactions: [MessageReaction]
    /// The sender's name on an incoming text in a group conversation (MSGR-6.3-IOS): the sender's direct conversation
    /// title, else the roster's display name, else "Unknown". Nil outside groups and on outgoing or system rows. Never
    /// an
    /// aci.
    public let senderName: String?
    /// The message's files in document order (MSGR-5.5-IOS); empty for a text. Carries no key or remote id.
    public let attachments: [AttachmentDescriptor]
    /// The text's link-preview card (MSGR-5.13-IOS), or nil. Its thumbnail is NOT one of `attachments`.
    public let linkPreview: LinkPreviewDescriptor?
    public let story: StoryReplyPreview? // MSGR-23.6-IOS: a reply's / story reaction's story; nil otherwise.

    public init(
        id: String,
        direction: MessageDirection,
        kind: MessageKind,
        systemType: SystemMessageType?,
        timestamp: Int64,
        body: String?,
        status: MessageStatus?,
        quote: QuotePreview?,
        editedAt: Int64? = nil,
        reactions: [MessageReaction] = [],
        senderName: String? = nil,
        attachments: [AttachmentDescriptor] = [],
        linkPreview: LinkPreviewDescriptor? = nil,
        story: StoryReplyPreview? = nil
    ) {
        self.story = story
        self.linkPreview = linkPreview
        self.senderName = senderName
        self.id = id
        self.direction = direction
        self.kind = kind
        self.systemType = systemType
        self.timestamp = timestamp
        self.body = body
        self.status = status
        self.quote = quote
        self.editedAt = editedAt
        self.reactions = reactions
        self.attachments = attachments
    }
}

/// Everything the conversation screen renders, read in ONE database read. `messages` are the newest
/// `MessageStore.conversationWindow` messages, oldest first (timestamp, then insertion order). Carries no aci or
/// number.
public struct ConversationSnapshot: Equatable, Sendable {
    public let id: String
    /// The display name, or nil when unknown.
    public let title: String?
    /// Whether the peer's safety number was verified (MSGR-2.7-IOS): true only when at least one identity key is stored
    /// for the peer and EVERY one of its device rows is `IdentityTrust.verified`. False for a trust-on-first-use or a
    /// changed key, a peer with no key yet, groups and note to self.
    public let isVerified: Bool
    /// Whether one of the peer's identity keys changed and the user has not accepted it yet
    /// (`IdentityTrust.changedUnverified`): the screen shows the change and blocks sending until Accept.
    public let safetyNumberChanged: Bool
    /// The disappearing-message timer, or nil when off (MSGR-5.3-IOS sets it).
    public let timerSeconds: Int?
    /// When the peer's last `started` typing indicator arrived (ms-epoch), or nil when they are not typing.
    public let typingSince: Int64?
    public let messages: [ConversationMessage]
    /// The pinned messages' ids, most recently pinned first; at most `MessageStore.maxPins` (MSGR-5.7-IOS). A pinned
    /// message older than the snapshot's window is still named here.
    public let pinnedMessageIDs: [String]
    /// Whether the user has accepted the conversation (MSGR-5.7-IOS); `.pending` shows Accept / Block / Report
    /// instead of the composer.
    public let requestState: ConversationRequestState
    /// Whether the peer is blocked (MSGR-5.7-IOS): the composer is replaced by "You blocked this person · Unblock".
    public let isBlocked: Bool
    /// Whether this is a group conversation (MSGR-6.3-IOS): the header opens Group info instead of Verify.
    public let isGroup: Bool
    /// The peer's decrypted profile picture (MSGR-2.15-IOS), the same bytes the chat-list row shows; nil when the peer
    /// has none or its key is not shared yet, and always nil for groups and note to self.
    public let peerAvatar: Data?
    /// Whether the user muted the conversation's notifications (MSGR-18.2-IOS, `conversations.muted`, v19).
    public let isMuted: Bool
    /// The peer's decrypted profile name (MSGR-18.2-IOS's Profile name row): the last successful fetch's nonblank
    /// name, nil when none is shared yet, and always nil for groups and note to self.
    public let profileName: String?
    /// The peer's known username (`name.NN`, MSGR-18.2-IOS's Username row), nil when unknown, and always nil for
    /// groups and note to self.
    public let username: String?
    /// The private nickname this account gave the peer (MSGR-18.5-IOS, `peer_profiles.nickname`, v20): nil when none
    /// is set, and always nil for groups and note to self. When set it is also the `title`.
    public let nickname: String?
    /// The address-book name of the contact the user chose (MSGR-2.12-IOS, `peer_profiles.contact_name`): the
    /// display-name fallback a nickname replaces, nil when none is stored, and always nil for groups and note to self.
    public let contactName: String?

    public init(
        id: String,
        title: String?,
        isVerified: Bool,
        timerSeconds: Int?,
        typingSince: Int64?,
        messages: [ConversationMessage],
        safetyNumberChanged: Bool = false,
        pinnedMessageIDs: [String] = [],
        requestState: ConversationRequestState = .accepted,
        isBlocked: Bool = false,
        isGroup: Bool = false,
        peerAvatar: Data? = nil,
        isMuted: Bool = false,
        profileName: String? = nil,
        username: String? = nil,
        nickname: String? = nil,
        contactName: String? = nil
    ) {
        self.nickname = nickname
        self.contactName = contactName
        self.isMuted = isMuted
        self.profileName = profileName
        self.username = username
        self.isGroup = isGroup
        self.peerAvatar = peerAvatar
        self.id = id
        self.title = title
        self.isVerified = isVerified
        self.safetyNumberChanged = safetyNumberChanged
        self.timerSeconds = timerSeconds
        self.typingSince = typingSince
        self.messages = messages
        self.pinnedMessageIDs = pinnedMessageIDs
        self.requestState = requestState
        self.isBlocked = isBlocked
    }
}
