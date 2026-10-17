import Foundation

/// The screens the conversation opens (Verify safety number, Timer) and Reset secure session. Kept apart from
/// `ConversationModel` so the class stays within the type length limit; everything still goes through the seams.
public extension ConversationModel {
    /// Reset secure session (an Undecryptable row's button): fire-and-forget through the messaging seam, like typing.
    func resetSecureSession() {
        let messaging = messaging
        let conversationID = conversationID
        Task { try? await messaging.resetSecureSession(conversationID: conversationID) }
    }

    /// The Verify safety number screen's model for this conversation (the header's name and the same seam).
    func makeSafetyNumberModel() -> SafetyNumberModel {
        SafetyNumberModel(conversationID: conversationID, name: header.name, safetyNumbers: safetyNumbers)
    }

    /// The Timer screen's model for this conversation (MSGR-5.3-IOS): the current timer selected, and a pick saved
    /// through the messaging seam (stores it, inserts the system row, tells the peer). While the screen is open, every
    /// observed snapshot hands it the stored timer (`TimerModel.timerChanged`, MSGR-11.25-IOS), so a peer's change
    /// never leaves it showing a stale selection.
    func makeTimerModel() -> TimerModel {
        let messaging = messaging
        let conversationID = conversationID
        let model = TimerModel(selectedSeconds: snapshot?.timerSeconds, backLabel: TimerPresenter.backToConversation) {
            try await messaging.setTimer(conversationID: conversationID, seconds: $0)
        }
        timerModel = model
        return model
    }
}
