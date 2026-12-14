import Foundation
import MsgrStorage

/// The notification vocabulary the app and its Notification Service Extension share (MSGR-4.21-IOS): ONE copy of the
/// relay's alert marker, the tap route's key and the generic copy, so the extension's rewrite and the app's own banner
/// and tap parser can never drift apart.
///
/// Invariants: the relay's alert carries no sender, message id, plaintext or key material; a rewritten notification's
/// `userInfo` holds ONLY `localMessageIDKey` (the stored message's random local id) — never content, an aci or a
/// number.
public enum NotificationPayload {
    /// The versioned marker the relay (MSGR-1.16-SERVER) sets on a mutable alert push.
    public static let remoteAlertMarker = "msgr.remote-alert"
    /// The key of the random local message id a tap routes by (`MessageNotificationTap`, `NotificationRoute`).
    public static let localMessageIDKey = "msgr.local-message-id"
    /// The generic body every notification shows unless a preview is allowed.
    public static let genericBody = "New message"
    /// MSGR-33.10-IOS: a locked chat's notification names nobody — an EMPTY title (iOS then shows the app's name) —
    /// and is grouped under ONE fixed thread that carries no conversation or person.
    public static let lockedTitle = ""
    public static let lockedThread = "msgr.locked"
    /// The title of a conversation without one (the app's `ConversationPresenter.name(nil)`; pinned equal by tests).
    public static let untitled = "Unknown"

    /// MSGR-11.86-IOS: the title a notification shows for a stored conversation title — trimmed of surrounding
    /// whitespace and newlines, `untitled` when absent or blank. The app's banner names a conversation by
    /// `ConversationPresenter.name`, which this module cannot import; NotificationTitleParityTests pins the two equal,
    /// so the extension's rewrite and the app's own banner can never title (or thread) the same message differently.
    public static func title(from stored: String?) -> String {
        let trimmed = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? untitled : trimmed
    }

    /// MSGR-19.5-IOS / MSGR-5.26-IOS: the ONE copy of a reaction notification's body, shared by the app's banner /
    /// local notification and the extension's rewrite, picked by the reaction's emoji and never by what was reacted to:
    /// "<name> liked your message" for 👍, "… disliked your message" for 👎, "… loves your message" for ❤️ and
    /// "… reacted to your message" for any other emoji. Variation selectors and skin tones are ignored; any other
    /// sequence (another heart, a ZWJ sequence) falls back to "reacted to". `name` is the notification's title
    /// (`title(from:)`), so the body never names anyone else.
    public static func reactionBody(name: String, emoji: String) -> String {
        switch baseScalars(of: emoji) {
        case [0x1F44D]: "\(name) liked your message"
        case [0x1F44E]: "\(name) disliked your message"
        case [0x2764]: "\(name) loves your message"
        default: "\(name) reacted to your message"
        }
    }

    /// `emoji`'s scalars without the variation selectors (U+FE0E / U+FE0F) and the skin-tone modifiers, so 👍🏽 and
    /// ❤ + U+FE0F compare as their base emoji. A ZWJ sequence keeps its joiner and so never equals a single base.
    private static func baseScalars(of emoji: String) -> [UInt32] {
        emoji.unicodeScalars
            .filter { $0.value != 0xFE0E && $0.value != 0xFE0F && !$0.properties.isEmojiModifier }
            .map(\.value)
    }

    /// MSGR-19.5-IOS: a reaction notification's title (the reactor's display name, by `title(from:)`) and body
    /// (`reactionBody`, MSGR-5.26-IOS: by the stored emoji), composed on the device from what the decrypted reaction
    /// stored — never from the push. The body carries no message text, so — like the title — it is shown whatever
    /// "Show message text" or App lock say.
    public static func reactionCopy(for notification: ReactionNotification) -> (title: String, body: String) {
        let name = title(from: notification.title)
        return (name, reactionBody(name: name, emoji: notification.emoji))
    }

    /// True for the relay's alert push: the versioned marker AND an OS alert. A silent or control push is not one.
    public static func isRemoteAlert(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard userInfo[remoteAlertMarker] as? Bool == true,
              let aps = userInfo["aps"] as? [String: Any]
        else { return false }
        return aps["alert"] != nil
    }

    /// The rewritten notification's metadata: the local message id and nothing else.
    public static func userInfo(messageID: String) -> [AnyHashable: Any] {
        [localMessageIDKey: messageID]
    }
}

/// The fail-closed preview decision of MSGR-4.10-IOS, shared by the app (`DeliveryModel+Preview.swift`) and the
/// extension: the body may be the decrypted text ONLY while "Show message text" is stored ON, there is text, and the
/// app lock is known NOT to require authentication. An unreadable setting (nil) is off; an unknown lock state (nil)
/// counts as locked.
public enum NotificationPreviewGate {
    public static func allows(previewsOn: Bool?, text: String?, requiresAuthentication: Bool?) -> Bool {
        previewsOn == true && text != nil && requiresAuthentication == false
    }
}
