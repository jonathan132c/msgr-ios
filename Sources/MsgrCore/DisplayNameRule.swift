import Foundation

/// The one rule for what a direct conversation is called (MSGR-2.9-IOS, MSGR-2.12-IOS, MSGR-18.5-IOS): the private
/// nickname this account gave the contact, else a decrypted, nonblank profile name, else the validated username this
/// device used to start the conversation, else the nonblank name the device's address book gave the contact the user
/// picked in Find contacts, else nil — which every screen renders as "Unknown".
///
/// Invariants: the result is only ever one of those four trusted local facts, in that order. It is never an aci, never
/// a phone number, and never a guess: with none of them known it is nil. MsgrStorage applies it in Swift
/// (`PeerProfileStore.refreshTitle` writes its result into `conversations.title`, which every surface reads — the chat
/// list row, the conversation header, the contact profile, notification titles, group member rows, the call screen and
/// the safety-number rows), so there is no second, SQL spelling of the chain to drift; `DisplayNameRuleTests` pins the
/// order and the storage tests pin the stored title.
public enum DisplayNameRule {
    /// The display name for a peer, or nil when nothing trusted is known. `nickname` (MSGR-18.5-IOS) wins whenever it
    /// is a valid `ContactNickname`; `deviceContactName` is used only when neither a profile name nor a username
    /// resolves; it is trimmed, and a blank one counts as unknown.
    public static func resolve(
        nickname: String? = nil,
        profileName: String?,
        username: String?,
        deviceContactName: String? = nil
    ) -> String? {
        if let nickname = nickname.flatMap(ContactNickname.init) {
            return nickname.value
        }
        if let name = profileName.flatMap(ProfileName.init) {
            return name.value
        }
        if let username = username.flatMap(Username.init) {
            return username.value
        }
        if let contact = deviceContactName?.trimmingCharacters(in: .whitespacesAndNewlines), !contact.isEmpty {
            return contact
        }
        return nil
    }
}
