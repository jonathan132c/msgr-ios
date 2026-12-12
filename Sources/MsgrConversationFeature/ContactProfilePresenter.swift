import Foundation
import MsgrCore
import MsgrStorage

/// What the contact profile (MSGR-18.2-IOS) shows beyond the conversation header's name, check and picture, mapped
/// from the observed `ConversationSnapshot` once per snapshot (it rides on `ConversationHeaderContent.contact`), so
/// every value follows the STORE: the muted flag, the timer, the block flag and the peer's profile name / username.
/// Carries no aci and no number.
public struct ContactProfileDetails: Equatable, Sendable {
    /// The peer's decrypted profile name; nil (the row hidden) when none is shared.
    public var profileName: String?
    /// The peer's username (`name.NN`); nil (the row hidden) when unknown.
    public var username: String?
    /// The conversation's disappearing-message timer; nil when Off.
    public var timerSeconds: Int?
    /// The conversation's stored Mute notifications flag.
    public var isMuted = false
    /// The conversation's stored block flag.
    public var isBlocked = false
    /// The private nickname this account gave the peer (MSGR-18.5-IOS); nil when none is set.
    public var nickname: String?
    /// The stored address-book name of the chosen contact (MSGR-2.12-IOS); what a nickname replaces when no profile
    /// name or username is known. Nil when none is stored.
    public var contactName: String?
    /// This account's stored Require screenshot blocking switch for the peer (MSGR-33.10-IOS).
    public var ownScreenshotRequirement = false

    public init(
        profileName: String? = nil,
        username: String? = nil,
        timerSeconds: Int? = nil,
        isMuted: Bool = false,
        isBlocked: Bool = false,
        nickname: String? = nil,
        contactName: String? = nil,
        ownScreenshotRequirement: Bool = false
    ) {
        self.ownScreenshotRequirement = ownScreenshotRequirement
        self.nickname = nickname
        self.contactName = contactName
        self.profileName = profileName
        self.username = username
        self.timerSeconds = timerSeconds
        self.isMuted = isMuted
        self.isBlocked = isBlocked
    }

    /// The details a snapshot stores; a group has no peer, so it has no profile name or username.
    public init(snapshot: ConversationSnapshot) {
        self.init(
            profileName: snapshot.isGroup ? nil : snapshot.profileName,
            username: snapshot.isGroup ? nil : snapshot.username,
            timerSeconds: snapshot.timerSeconds,
            isMuted: snapshot.isMuted,
            isBlocked: snapshot.isBlocked,
            nickname: snapshot.isGroup ? nil : snapshot.nickname,
            contactName: snapshot.isGroup ? nil : snapshot.contactName,
            ownScreenshotRequirement: snapshot.ownScreenshotRequirement
        )
    }
}

/// The contact profile's copy (MSGR-18.2-IOS, the Contact info artboard). Pure: every string is a function of the
/// stored values, so the presenter tests pin exactly what the screen reads.
public enum ContactProfilePresenter {
    /// The back control's label.
    public static let backLabel = TimerPresenter.backToConversation
    /// The Back label of the screens the profile pushes (Verify safety number, Disappearing messages): their Back
    /// returns to the profile, not the conversation.
    public static let pushedScreenBackLabel = TimerPresenter.backToContactProfile
    /// The conversation header's accessibility hint for the name block of a direct conversation.
    public static let openContactProfile = "Open contact profile"
    /// The three action buttons, in the artboard's order.
    public static let message = "Message"
    public static let voice = "Voice"
    public static let video = "Video"
    /// The identity card's rows.
    public static let profileNameTitle = "Profile name"
    public static let usernameTitle = "Username"
    /// The settings card's rows, in the artboard's order.
    public static let disappearingTitle = TimerPresenter.title
    public static let verifyTitle = ConversationPresenter.verifySafetyNumberTitle
    public static let muteTitle = "Mute notifications"
    /// The Verify safety number row's values.
    public static let verified = "Verified"
    public static let notVerified = "Not verified"
    /// The Mute notifications row's values.
    public static let on = "On"
    public static let off = "Off"
    /// The title's verified check, for VoiceOver.
    public static let verifiedCheckLabel = "Verified"
    /// Shown under the settings card when the muted flag could not be saved.
    public static let muteFailedText = "Could not save. Try again."
    /// The block confirmation's action and message.
    public static let blockConfirmMessage = "They won't be able to call or message you."

    /// The Disappearing messages row's value: the timer's label, "Off" when none ("1 week", "8 hours").
    public static func timerValue(seconds: Int?) -> String {
        DisappearingTimer.label(seconds: seconds)
    }

    /// The Verify safety number row's value.
    public static func verifyValue(isVerified: Bool) -> String {
        isVerified ? verified : notVerified
    }

    /// The Mute notifications row's value.
    public static func muteValue(isMuted: Bool) -> String {
        isMuted ? on : off
    }

    /// The note under the settings card while Mute notifications is On. The flag is only stored (nothing in the
    /// notification path reads it yet), so the row must not promise silence: "Notifications from Mara still arrive
    /// for now." Nil while unmuted.
    public static func muteNote(name: String, isMuted: Bool) -> String? {
        guard isMuted else { return nil }
        return "Notifications from \(AddMembersPresenter.firstName(name)) still arrive for now."
    }

    /// The destructive button: "Block Mara", or "Unblock Mara" while blocked.
    public static func blockButtonTitle(name: String, isBlocked: Bool) -> String {
        "\(isBlocked ? "Unblock" : "Block") \(AddMembersPresenter.firstName(name))"
    }

    /// The block confirmation dialog's title and its destructive action: "Block Mara?" / "Block Mara".
    public static func blockConfirmTitle(name: String) -> String {
        "Block \(AddMembersPresenter.firstName(name))?"
    }

    /// A profile row's value: the stored text, or nil (the row hidden) when it is unknown or blank.
    public static func rowValue(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
