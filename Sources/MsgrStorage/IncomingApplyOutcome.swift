import Foundation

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
    /// MSGR-33.15-IOS: the envelope belongs to (or names) a group this device wiped, so only its guid was recorded:
    /// nothing recreated the group, no 1:1 conversation, nothing to announce. Also a 1:1 `groupDisband` that is not
    /// from an active member of a group this device holds (no confirmation, no pending row, no tombstone).
    case droppedForWipedGroup
    /// MSGR-33.15-IOS: a 1:1 `groupDisband` for `groupID` was recorded as awaiting its `GET /groups/{id}`
    /// confirmation; no message row, no conversation, nothing to announce.
    case groupDisbandRecorded(groupID: String)
    /// MSGR-33.10-IOS: a `screenshotPolicy` (a peer's, or another own device's `sentSync` of one) was recorded and,
    /// when newer than the stored one, applied; no message row, conversation, request or notification either way.
    case screenshotPolicyApplied
    /// MSGR-33.16-IOS: a peer device's `screenshotLock` was recorded (newest per device wins); no message row,
    /// conversation, unread count or notification.
    case screenshotLockApplied
    /// The sender has no conversation here (or is not a UUID), or a reaction / pin names no message here, so a receipt,
    /// typing indicator, reaction or pin was only recorded; also an own-device `sync` envelope with nothing to apply.
    case ignored
}
