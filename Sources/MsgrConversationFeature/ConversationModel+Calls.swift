import Foundation

/// Voice call (MSGR-8.3-IOS): the header's Voice call button starts a call through the messaging seam; the shell
/// places it with its call coordinator and presents the call screen. Kept apart from `ConversationModel` so the class
/// stays within the type length limit. Video call stays disabled until MSGR-8.4-IOS.
public extension ConversationModel {
    /// Whether Voice call is offered: a 1:1 chat (never a group) that is accepted, unblocked and whose safety number
    /// is trusted — exactly when the composer is live, since a call step is a message to the peer.
    var canStartVoiceCall: Bool {
        !isGroup && composerMode == .compose && snapshot != nil
    }

    /// Starts a voice call to the conversation's peer (the shell resolves the peer; the screen never holds an aci).
    /// False when it is not offered or the call could not be placed.
    @discardableResult
    func startVoiceCall() async -> Bool {
        guard canStartVoiceCall else { return false }
        do {
            try await messaging.startVoiceCall(conversationID: conversationID)
            return true
        } catch {
            return false
        }
    }
}
