import Foundation

/// Voice call (MSGR-8.3-IOS) and Video call (MSGR-8.4-IOS): the header's call buttons start a call through the
/// messaging seam; the shell places it with its ONE call coordinator and presents the call screen. Kept apart from
/// `ConversationModel` so the class stays within the type length limit.
public extension ConversationModel {
    /// Whether Voice call is offered: a 1:1 chat (never a group) that is accepted, unblocked and whose safety number
    /// is trusted — exactly when the composer is live, since a call step is a message to the peer.
    var canStartVoiceCall: Bool {
        !isGroup && composerMode == .compose && snapshot != nil
    }

    /// Whether Video call is offered: exactly where Voice call is (the same signaling path and the same peer rules).
    var canStartVideoCall: Bool {
        canStartVoiceCall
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

    /// The header's Video call action: nil (the button disabled) unless `canStartVideoCall`. The shell presents the
    /// call screen once the call is placed.
    var videoCallAction: (() -> Void)? {
        guard canStartVideoCall else { return nil }
        let model = self
        return { Task { await model.startVideoCall() } }
    }

    /// Starts a video call to the conversation's peer (camera access is asked in context by the shell). False when it
    /// is not offered or the call could not be placed.
    @discardableResult
    func startVideoCall() async -> Bool {
        guard canStartVideoCall else { return false }
        do {
            try await messaging.startVideoCall(conversationID: conversationID)
            return true
        } catch {
            return false
        }
    }
}
