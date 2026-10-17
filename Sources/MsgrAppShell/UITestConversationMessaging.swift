#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrStorage

    /// Local storage-backed sends for the scrolling UI regression; never built in Release.
    struct UITestConversationMessaging: ConversationMessaging {
        let database: LaunchDatabase

        static var isActive: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll")
        }

        static func seed(_ database: MsgrDatabase) throws(MsgrStorageError) {
            guard isActive else { return }
            let store = ConversationStore(database: database)
            for index in 0 ..< 60 {
                try store.insertMessage(NewMessage(
                    id: "scroll-history-\(index)", conversationID: ConversationFixture.conversationID,
                    timestamp: Int64(ConversationFixture.artboardNow(calendar: UITestLaunchMode.fixtureCalendar)
                        .timeIntervalSince1970 * 1000) + Int64(index), body: "Scroll history \(index)",
                    direction: .incoming
                ))
            }
        }

        func sendText(conversationID: String, body: String, quoteMessageID _: String?) async throws {
            let store = try MessageStore(database: database.database())
            let id = try store.insertOutgoing(
                conversationID: conversationID, body: body, quote: nil,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            )
            try store.markSent(messageID: id)
        }

        func conversationViewed(conversationID _: String) async throws {}
        func sendTyping(_: TypingAction, conversationID _: String) async throws {}
        func resetSecureSession(conversationID _: String) async throws {}
        func sendAttachment(conversationID _: String, draft _: AttachmentDraft) async throws {}
        func fetchPendingAttachments(conversationID _: String) async {}
        func setTimer(conversationID _: String, seconds _: Int) async throws {}

        // MSGR-5.7-IOS: the scrolling regression exercises none of these; nothing leaves the device.
        func sendReaction(
            conversationID _: String,
            messageID _: String,
            emoji _: String,
            remove _: Bool
        ) async throws {}

        func sendEdit(conversationID _: String, messageID _: String, body _: String) async throws {}
        func sendPin(conversationID _: String, messageID _: String, unpin _: Bool) async throws {}
        func acceptRequest(conversationID _: String) async throws {}
        func block(conversationID _: String) async throws {}
        func unblock(conversationID _: String) async throws {}
        func report(conversationID _: String) async throws {}
    }
#endif
