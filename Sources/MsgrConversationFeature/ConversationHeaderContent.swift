import Foundation

/// The header as the screen draws it.
public struct ConversationHeaderContent: Equatable, Sendable {
    public let name: String
    public let initials: String
    /// Index into `MsgrColor.avatarTints`, the same as the conversation's chat-list row.
    public let tintIndex: Int
    public let isVerified: Bool
    /// "Disappears after 1 week" while a disappearing-message timer is set (MSGR-5.3-IOS); "" when it is Off.
    public let subtitle: String
    /// A group conversation (MSGR-6.3-IOS): the name block opens Group info instead of Verify safety number.
    public var isGroup = false
    /// The peer's decrypted profile picture (MSGR-2.15-IOS), drawn instead of the initials when it decodes; nil (the
    /// initials placeholder) when the peer has none or its key is not shared yet. MSGR-6.16-IOS: in a group, the group
    /// photo (nil while the group has none).
    public var peerAvatar: Data?
    /// What the contact profile shows beyond the name, check and picture (MSGR-18.2-IOS), from the same snapshot.
    public var contact = ContactProfileDetails()
    /// MSGR-33.10-IOS: the other side's screenshot requirement applies (the peer's in a 1:1 chat, the group's flag in a
    /// group); the conversation locks while it holds and this device's Block screenshots is off.
    public var screenshotRequirementApplies = false
    /// MSGR-33.16-IOS: some device of the peer last reported itself locked out of this chat (the newest
    /// `screenshotLock` per device); the conversation shows a banner above the composer while it holds.
    public var peerReportsScreenshotLock = false
    /// MSGR-33.7-IOS: the peer's phone allows screenshots (their published flag opened to true), so the avatar
    /// draws the warning dot; always false in a group and Note to Self.
    public var peerScreenshotsAllowed = false

    /// What VoiceOver reads for the header's tile when it draws the picture. A group's reads "group photo", as Group
    /// info's hero does (MSGR-6.16-IOS).
    public var pictureLabel: String {
        isGroup ? "\(name), group photo" : "\(name), profile picture"
    }

    /// What VoiceOver reads for the header's tile when it draws the initials placeholder — also when stored bytes do
    /// not decode, so VoiceOver never announces a picture that is not on screen.
    public var placeholderLabel: String {
        isGroup ? "\(name), no group photo" : "\(name), no profile picture"
    }

    /// What VoiceOver reads for the header's tile given the stored picture alone: `pictureLabel` with bytes,
    /// `placeholderLabel` without. The tile picks between the two by what it actually decoded.
    public var avatarLabel: String {
        peerAvatar == nil ? placeholderLabel : pictureLabel
    }
}
