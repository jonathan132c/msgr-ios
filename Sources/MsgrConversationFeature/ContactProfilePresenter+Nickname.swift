import Foundation
import MsgrCore

/// The contact profile's nickname copy (MSGR-18.5-IOS, the Nickname artboard). Pure: every string is a function of the
/// stored values and the draft, so the presenter tests pin exactly what the screen and the sheet read.
public extension ContactProfilePresenter {
    /// The Nickname row's secondary line, set or not.
    static let nicknameRowDetail = "Only you see this"
    /// The Nickname row's text while none is set.
    static let addNickname = "Add nickname"
    /// The sheet's field label.
    static let nicknameFieldLabel = "NICKNAME"
    /// The sheet's preview card title.
    static let nicknamePreviewTitle = "Preview in your chat list"
    /// The sheet's buttons.
    static let saveNickname = "Save nickname"
    static let cancelNickname = "Cancel"
    static let removeNickname = "Remove nickname"
    /// Shown in the sheet when the nickname could not be saved or removed.
    static let nicknameFailedText = "Could not save. Try again."

    /// The Nickname row's text: "Nickname: Mars", or "Add nickname" while none is set.
    static func nicknameRowTitle(nickname: String?) -> String {
        guard let nickname = rowValue(nickname) else { return addNickname }
        return "Nickname: \(nickname)"
    }

    /// The name the contact shares (the profile name, else the username), or nil: what the nickname replaces.
    static func sharedName(profileName: String?, username: String?) -> String? {
        rowValue(profileName) ?? rowValue(username)
    }

    /// The line under the profile title while a nickname is set: "Nickname · profile name Mara Okafor", the username
    /// when no profile name is shared ("Nickname · username mara.42"), "Nickname" with neither. Nil without a nickname.
    static func nicknameSubtitle(nickname: String?, profileName: String?, username: String?) -> String? {
        guard rowValue(nickname) != nil else { return nil }
        if let profileName = rowValue(profileName) {
            return "Nickname · profile name \(profileName)"
        }
        if let username = rowValue(username) {
            return "Nickname · username \(username)"
        }
        return "Nickname"
    }

    /// The name the nickname replaces: what the display-name rule shows WITHOUT a nickname — the profile name, else the
    /// username, else the stored address-book contact name, else "Unknown". Never the conversation title, which is the
    /// nickname itself while one is set.
    static func replacedName(profileName: String?, username: String?, contactName: String?) -> String {
        DisplayNameRule.resolve(profileName: profileName, username: username, deviceContactName: contactName)
            ?? ConversationPresenter.unknownName
    }

    /// The sheet's title: "Nickname for Mara Okafor" (the name the nickname replaces, `replacedName`).
    static func nicknameSheetTitle(profileName: String?, username: String?, contactName: String?) -> String {
        "Nickname for \(replacedName(profileName: profileName, username: username, contactName: contactName))"
    }

    /// The sheet's explanation: "Only you see this. It replaces their profile name and username everywhere in the app,
    /// on all your linked devices. Mara is never told."
    static func nicknameSheetCopy(profileName: String?, username: String?, contactName: String?) -> String {
        let name = replacedName(profileName: profileName, username: username, contactName: contactName)
        return "Only you see this. It replaces their profile name and username everywhere in the app, "
            + "on all your linked devices. \(AddMembersPresenter.firstName(name)) is never told."
    }

    /// The live counter: "<n>/32", n in user-perceived characters.
    static func nicknameCounter(draft: String) -> String {
        "\(draft.count)/\(ContactNickname.maxLength)"
    }

    /// The name the chat list would show if `draft` were saved: the trimmed draft, else (an empty draft) what the
    /// rule falls back to after a removal — `replacedName`.
    static func nicknamePreviewName(
        draft: String,
        profileName: String?,
        username: String?,
        contactName: String?
    ) -> String {
        DisplayNameRule.resolve(
            nickname: draft,
            profileName: profileName,
            username: username,
            deviceContactName: contactName
        ) ?? ConversationPresenter.unknownName
    }

    /// Whether Save nickname is enabled: the trimmed draft is a valid nickname and differs from the stored one.
    static func canSaveNickname(draft: String, stored: String?) -> Bool {
        guard let nickname = ContactNickname(draft) else { return false }
        return nickname.value != stored
    }
}
