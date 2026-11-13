import Foundation

/// The screens the conversation opens (the contact profile, Verify safety number, Timer) and Reset secure session. Kept
/// apart from `ConversationModel` so the class stays within the type length limit; everything still goes through the
/// seams.
public extension ConversationModel {
    /// The contact profile's model (MSGR-18.2-IOS): a direct conversation's header destination. It reads this model's
    /// observed snapshot, so it never opens a second observation.
    func makeContactProfileModel() -> ContactProfileModel {
        ContactProfileModel(conversation: self)
    }

    /// Reset secure session (an Undecryptable row's button): fire-and-forget through the messaging seam, like typing.
    func resetSecureSession() {
        let messaging = messaging
        let conversationID = conversationID
        Task { try? await messaging.resetSecureSession(conversationID: conversationID) }
    }

    /// The Verify safety number screen's model for this conversation (the header's displayed name and the same seam);
    /// MSGR-18.5-IOS: with the stored nickname and the name it replaces, for the "<nickname> is your nickname for …"
    /// line.
    func makeSafetyNumberModel() -> SafetyNumberModel {
        let contact = header.contact
        return SafetyNumberModel(
            conversationID: conversationID,
            name: header.name,
            safetyNumbers: safetyNumbers,
            nickname: ContactProfilePresenter.rowValue(contact.nickname),
            sharedName: ContactProfilePresenter.sharedName(profileName: contact.profileName, username: contact.username)
        )
    }

    /// The Timer screen's model for this conversation (MSGR-5.3-IOS): the current timer selected, and a pick saved
    /// through the messaging seam (stores it, inserts the system row, tells the peer). While the screen is open, every
    /// observed snapshot hands it the stored timer (`TimerModel.timerChanged`, MSGR-11.25-IOS), so a peer's change
    /// never leaves it showing a stale selection. `backLabel` names the screen its Back returns to.
    func makeTimerModel(backLabel: String = TimerPresenter.backToConversation) -> TimerModel {
        let messaging = messaging
        let conversationID = conversationID
        let model = TimerModel(selectedSeconds: snapshot?.timerSeconds, backLabel: backLabel) {
            try await messaging.setTimer(conversationID: conversationID, seconds: $0)
        }
        timerModel = model
        return model
    }
}

/// The safety-number change banner and its Accept, kept outside the class body (its length limit; moved out of
/// ConversationModel.swift by MSGR-21.2-IOS).
public extension ConversationModel {
    /// "Your safety number with <name> has changed": the blocked composer's banner.
    var safetyNumberChangedText: String {
        ConversationPresenter.safetyNumberChangedText(name: header.name)
    }

    /// "Accept new safety number" (the blocked composer's button), through the safety-number seam: the observed
    /// snapshot lifts `isSendBlocked` once storage committed it; a write that throws sets `acceptFailed` and leaves the
    /// banner up. Accepting does not verify the contact.
    func acceptSafetyNumber() {
        acceptFailed = false
        let safetyNumbers = safetyNumbers
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await safetyNumbers.acceptSafetyNumberChange(conversationID: conversationID)
            } catch {
                self?.acceptFailed = true
            }
        }
    }
}
