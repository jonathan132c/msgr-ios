import Foundation
import MsgrCore

/// The contact profile's private nickname (MSGR-18.5-IOS): the Nickname row, the hero's subtitle and the nickname
/// sheet's state.
///
/// Invariants:
/// - The stored nickname is read from the conversation's ONE observed snapshot (`details.nickname`); Save and Remove
///   write only through `ConversationMessaging.setNickname`, and the row, title and subtitle then follow the next
///   snapshot — never a local copy.
/// - The draft never holds more than 32 user-perceived characters: input past the cap is refused (`updateNicknameDraft`
///   keeps the first 32), so the counter never reads more than 32/32.
/// - Save is enabled only while the trimmed draft is a valid nickname different from the stored one; Remove is offered
///   only while one is set.
/// - At most one write is in flight (MSGR-11.141-IOS): while `isWritingNickname` is set, Save / Remove / Return are
///   refused and Save and Remove are drawn disabled.
/// - Nothing here logs or holds an aci.
public extension ContactProfileModel {
    /// The stored nickname, nil when none is set.
    var nickname: String? {
        ContactProfilePresenter.rowValue(details.nickname)
    }

    /// The Nickname row's text: "Nickname: Mars" or "Add nickname".
    var nicknameRowTitle: String {
        ContactProfilePresenter.nicknameRowTitle(nickname: nickname)
    }

    /// The line under the title while a nickname is set ("Nickname · profile name Mara Okafor"), else nil.
    var nicknameSubtitle: String? {
        ContactProfilePresenter.nicknameSubtitle(
            nickname: nickname,
            profileName: details.profileName,
            username: details.username
        )
    }

    /// The sheet's title, naming what the nickname replaces — never the conversation title, which is the nickname.
    var nicknameSheetTitle: String {
        ContactProfilePresenter.nicknameSheetTitle(
            profileName: details.profileName,
            username: details.username,
            contactName: details.contactName
        )
    }

    var nicknameSheetCopy: String {
        ContactProfilePresenter.nicknameSheetCopy(
            profileName: details.profileName,
            username: details.username,
            contactName: details.contactName
        )
    }

    var nicknameCounter: String {
        ContactProfilePresenter.nicknameCounter(draft: nicknameDraft)
    }

    /// Save is enabled for a changed, non-blank draft — and never while a write is in flight (MSGR-11.141-IOS).
    var canSaveNickname: Bool {
        !isWritingNickname && ContactProfilePresenter.canSaveNickname(draft: nicknameDraft, stored: nickname)
    }

    /// Remove nickname is shown only while one is set (drawn disabled, never hidden, while a write is in flight).
    var canRemoveNickname: Bool {
        nickname != nil
    }

    /// The name the preview card draws exactly as the chat list row would.
    var nicknamePreviewName: String {
        ContactProfilePresenter.nicknamePreviewName(
            draft: nicknameDraft,
            profileName: details.profileName,
            username: details.username,
            contactName: details.contactName
        )
    }

    /// The preview card's initials (the chat list row's `AvatarMonogram`).
    var nicknamePreviewInitials: String {
        AvatarMonogram.initials(for: nicknamePreviewName)
    }

    // MARK: Actions

    /// The Nickname row: opens the sheet with the field pre-filled with the stored nickname.
    func beginEditingNickname() {
        nicknameDraft = nickname ?? ""
        nicknameFailed = false
        isEditingNickname = true
    }

    /// The field changed: keeps at most `ContactNickname.maxLength` characters (input past the cap is refused).
    func updateNicknameDraft(_ text: String) {
        let capped = ContactNickname.capped(text)
        guard capped != nicknameDraft else { return }
        nicknameDraft = capped
    }

    /// Cancel: closes the sheet, writes nothing.
    func cancelNickname() {
        isEditingNickname = false
        nicknameFailed = false
    }

    /// Save nickname: writes the trimmed draft through the seam; the sheet closes once it was stored.
    @discardableResult
    func saveNickname() -> Task<Void, Never>? {
        guard canSaveNickname, let value = ContactNickname(nicknameDraft)?.value else { return nil }
        return writeNickname(value)
    }

    /// Remove nickname: removes it through the seam; the title falls back to the profile name or username.
    @discardableResult
    func removeNickname() -> Task<Void, Never>? {
        guard canRemoveNickname else { return nil }
        return writeNickname(nil)
    }

    /// The one write path (Save, Return in the field, Remove): refused (nil) while a write is in flight, so a pending
    /// write is never fired twice; `isWritingNickname` is cleared once the seam returns or throws.
    private func writeNickname(_ value: String?) -> Task<Void, Never>? {
        guard !isWritingNickname else { return nil }
        isWritingNickname = true
        nicknameFailed = false
        let messaging = conversation.messaging
        let conversationID = conversation.conversationID
        return Task { [weak self] in
            do {
                try await messaging.setNickname(conversationID: conversationID, nickname: value)
                self?.isWritingNickname = false
                self?.isEditingNickname = false
            } catch {
                self?.isWritingNickname = false
                self?.nicknameFailed = true
            }
        }
    }
}
