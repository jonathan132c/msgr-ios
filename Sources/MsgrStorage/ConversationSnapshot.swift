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

/// What a system row stands for, beyond its body text. Mirrors the `messages.system_type` CHECK constraint (v8).
public enum SystemMessageType: String, Equatable, Sendable {
    /// A content document of a kind (or version) this build cannot show; kept, never dropped.
    case unsupported
    /// An envelope LibSignalClient could not decrypt (MSGR-4.7-IOS): recorded and acked so it cannot block the
    /// queue; the row offers Reset secure session.
    case undecryptable
    /// The peer's identity key changed (MSGR-2.7-IOS): "Your safety number with X has changed". Inserted by
    /// `MsgrSignalProtocolStore.saveIdentity` in the same transaction that replaced the key.
    case identityChanged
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
    /// reads it.
    case text(
        timestamp: Int64,
        body: String,
        quote: QuoteReference?,
        profileKey: Data? = nil,
        expireTimerSeconds: Int? = nil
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
    /// The sender's conversation timer was set (MSGR-5.3-IOS) and its change stored as system row `messageID`.
    case timerApplied(messageID: String, conversationID: String)
    /// A group key was stored (or rotated) for `groupID` (MSGR-6.3-IOS).
    case groupKeyApplied(groupID: String)
    /// A sender-key distribution was recorded for `groupID` (MSGR-6.3-IOS).
    case senderKeyRecorded(groupID: String)
    /// The sender has no conversation here (or is not a UUID), so a receipt or typing indicator was only recorded.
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
    /// The sender's name on an incoming text in a group conversation (MSGR-6.3-IOS): the sender's direct conversation
    /// title, else the roster's display name, else "Unknown". Nil outside groups and on outgoing or system rows. Never
    /// an
    /// aci.
    public let senderName: String?
    /// The message's files in document order (MSGR-5.5-IOS); empty for a text. Carries no key or remote id.
    public let attachments: [AttachmentDescriptor]

    public init(
        id: String,
        direction: MessageDirection,
        kind: MessageKind,
        systemType: SystemMessageType?,
        timestamp: Int64,
        body: String?,
        status: MessageStatus?,
        quote: QuotePreview?,
        senderName: String? = nil,
        attachments: [AttachmentDescriptor] = []
    ) {
        self.senderName = senderName
        self.id = id
        self.direction = direction
        self.kind = kind
        self.systemType = systemType
        self.timestamp = timestamp
        self.body = body
        self.status = status
        self.quote = quote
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
    /// Whether this is a group conversation (MSGR-6.3-IOS): the header opens Group info instead of Verify.
    public let isGroup: Bool

    public init(
        id: String,
        title: String?,
        isVerified: Bool,
        timerSeconds: Int?,
        typingSince: Int64?,
        messages: [ConversationMessage],
        safetyNumberChanged: Bool = false,
        isGroup: Bool = false
    ) {
        self.isGroup = isGroup
        self.id = id
        self.title = title
        self.isVerified = isVerified
        self.safetyNumberChanged = safetyNumberChanged
        self.timerSeconds = timerSeconds
        self.typingSince = typingSince
        self.messages = messages
    }
}
