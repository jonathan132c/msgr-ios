import Foundation

/// The change-chat-background flow (MSGR-29.2-IOS). Both entry points — a long-press on the background outside any
/// bubble and the header's overflow menu — only present the flow; the flow's Choose photo hands the picked bytes to
/// `setChatBackground`, its Remove photo calls `removeChatBackground`. Every write goes through
/// `ConversationMessaging.setChatBackground` off the main actor (the shell strips the photo's metadata and stores it in
/// the encrypted store); the screen draws only `chatBackground`, which the conversation's observed snapshot sets, so
/// what it shows is always the STORED background, never a local copy. A throw sets `interactionFailed`. Nothing logs.
public extension ConversationModel {
    /// Whether the flow offers Remove photo: only while a background is stored.
    var canRemoveChatBackground: Bool {
        chatBackground != nil
    }

    /// What both entry points run: opens the flow; nil (not offered) while the chat is a pending request or blocked,
    /// like the bubbles' long-press menu.
    var chatBackgroundAction: (() -> Void)? {
        guard composerMode != .messageRequest, composerMode != .blocked else { return nil }
        let model = self
        return { model.presentChatBackgroundFlow() }
    }

    /// Opens the change-chat-background flow.
    func presentChatBackgroundFlow() {
        isChatBackgroundFlowPresented = true
    }

    /// Stores `imageData` (the picked photo) as this conversation's background.
    func setChatBackground(_ imageData: Data) {
        writeChatBackground(imageData)
    }

    /// Restores the default background.
    func removeChatBackground() {
        writeChatBackground(nil)
    }

    private func writeChatBackground(_ imageData: Data?) {
        isChatBackgroundFlowPresented = false
        interactionFailed = false
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await messaging.setChatBackground(conversationID: conversationID, imageData: imageData)
            } catch {
                self?.interactionFailed = true
            }
        }
    }
}

extension ConversationModel {
    /// A picker that throws or returns no photo shows the same feedback as a failed write.
    func loadChatBackground(_ load: () async throws -> Data?) async {
        guard let data = try? await load() else {
            interactionFailed = true
            return
        }
        setChatBackground(data)
    }
}
