import Foundation
import MsgrStorage

/// One reaction pill under a bubble (MSGR-5.7-IOS): the emoji, how many reacted with it, and whether one of them is
/// this user (drawn outlined in the accent).
public struct ReactionPill: Equatable, Sendable, Hashable {
    public let emoji: String
    public let count: Int
    public let isMine: Bool

    public init(emoji: String, count: Int, isMine: Bool) {
        self.emoji = emoji
        self.count = count
        self.isMine = isMine
    }

    /// The pill's text: the emoji, then the count when more than one reacted ("❤️ 2").
    public var text: String {
        count > 1 ? "\(emoji) \(count)" : emoji
    }

    /// "❤️, 2 reactions, including yours".
    public var accessibilityLabel: String {
        let noun = count == 1 ? "reaction" : "reactions"
        return isMine ? "\(emoji), \(count) \(noun), including yours" : "\(emoji), \(count) \(noun)"
    }
}

/// The pinned banner at the top of the conversation (MSGR-5.7-IOS): "Pinned: <text>" and "1 of 3".
public struct PinnedBannerContent: Equatable, Sendable {
    /// The message the banner shows (and a tap scrolls to).
    public let messageID: String
    public let text: String
    public let counter: String
}

/// What replaces the composer (MSGR-5.7-IOS adds the request sheet and the blocked line to MSGR-2.7-IOS's banner).
public enum ComposerMode: Equatable, Sendable {
    /// The composer row.
    case compose
    /// A changed safety number blocks sending: the banner with Accept new safety number.
    case safetyNumberChanged
    /// A pending message request: Accept / Block / Report.
    case messageRequest
    /// The peer is blocked: "You blocked this person · Unblock".
    case blocked
}

public extension ConversationPresenter {
    /// The six emoji of the context menu's quick row.
    static let quickReactions = ["❤️", "👍", "👎", "😂", "😮", "😢"]
    /// The context menu's longer list, behind More.
    static let moreReactions = [
        "❤️", "👍", "👎", "😂", "😮", "😢", "🙏", "🎉", "🔥", "👏", "😍", "🤔",
        "😅", "😡", "💯", "✅", "👀", "🙌", "😴", "🤝", "💔", "✨", "😬", "🥲",
    ]
    /// The caption prefix of an edited message.
    static let editedLabel = "Edited"
    /// A system row recording refused content (an edit from the wrong sender or past 24 h).
    static let droppedContentText = "A message edit was ignored"
    /// The request sheet's buttons.
    static let acceptTitle = "Accept"
    static let blockTitle = "Block"
    static let reportTitle = "Report"
    /// The blocked composer line and its button: "You blocked this person · Unblock".
    static let blockedText = "You blocked this person"
    static let unblockTitle = "Unblock"
    /// What the screen says after Report; honest about where the report went.
    static let reportedText = "Blocked and removed. Reports stay on this device for now."
    /// Shown when Accept, Block, Unblock or Report could not be completed.
    static let requestActionFailedText = "Could not complete that. Try again."

    /// The line under the list when a reaction, edit, pin or delete could not be completed.
    static let interactionFailedText = "That could not be done. Try again."

    /// MSGR-11.32-IOS: what VoiceOver announces when the request notice (Report's confirmation, or that a request
    /// action failed) changes from `previous` to `current`: a notice that newly appears or changes, never a cleared
    /// one. VoiceOver does not read inserted text by itself; each request action clears the notice first, so a repeat
    /// failure is announced again.
    static func requestNoticeAnnouncement(previous: String?, current: String?) -> String? {
        guard let current, current != previous else { return nil }
        return current
    }

    /// MSGR-11.32-IOS: what VoiceOver announces when `interactionFailed` goes from `previous` to `current`: the failure
    /// line once it appears, nothing when it clears. Each interaction clears the flag first, so a repeat failure is
    /// announced again.
    static func interactionFailedAnnouncement(previous: Bool, current: Bool) -> String? {
        current && !previous ? interactionFailedText : nil
    }

    /// "<name> wants to message you." plus what accepting means.
    static func requestPrompt(name: String) -> String {
        "\(name) wants to message you. They won't know you've seen their messages until you accept."
    }

    /// "Edited · <caption>" when edited, else the caption.
    internal static func editedCaption(_ caption: String, edited: Bool) -> String {
        edited ? "\(editedLabel) · \(caption)" : caption
    }

    /// The banner for the pinned message at `index` (wrapping) of `snapshot`'s pins, most recent first; nil without
    /// pins. A pinned message outside the loaded window reads "Pinned message".
    func pinnedBanner(for snapshot: ConversationSnapshot, index: Int) -> PinnedBannerContent? {
        let pinned = snapshot.pinnedMessageIDs
        guard !pinned.isEmpty else { return nil }
        let position = ((index % pinned.count) + pinned.count) % pinned.count
        let id = pinned[position]
        let body = snapshot.messages.first { $0.id == id }?.body
        let text = body.map { "Pinned: \($0)" } ?? "Pinned message"
        return PinnedBannerContent(messageID: id, text: text, counter: "\(position + 1) of \(pinned.count)")
    }

    /// Whether this user may still edit `row`: its own text, at most 24 h old at `now`.
    static func isEditable(_ row: ConversationRow, now: Date) -> Bool {
        guard row.kind == .outgoing else { return false }
        let age = Int64((now.timeIntervalSince1970 * 1000).rounded()) - row.timestamp
        return age >= 0 && age <= MessageStore.editWindow
    }

    /// What replaces the composer for `snapshot`: a block first, then a pending request, then a changed safety number.
    /// Block leaves `request_state` alone (Unblock puts a chat back exactly where it was), so a blocked request is
    /// pending AND blocked; it shows "You blocked this person · Unblock", never the Accept / Block / Report panel.
    static func composerMode(for snapshot: ConversationSnapshot) -> ComposerMode {
        if snapshot.isBlocked {
            return .blocked
        }
        if snapshot.requestState == .pending {
            return .messageRequest
        }
        return snapshot.safetyNumberChanged ? .safetyNumberChanged : .compose
    }
}
