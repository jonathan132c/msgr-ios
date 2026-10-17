#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrStorage

    /// Local storage-backed sends for the scrolling UI regressions (`-msgr-ui-test-scroll`, with
    /// `-msgr-ui-test-chats conversation`); never built in Release.
    struct UITestConversationMessaging: ConversationMessaging {
        let database: LaunchDatabase

        /// How many history messages the scroll fixture adds after the artboard chat: at least 80 (MSGR-4.12-IOS),
        /// `scroll-history-0` the oldest and `scroll-history-83` the newest.
        static let historyCount = 84

        static var isActive: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll")
        }

        /// Seeds `historyCount` incoming messages of one to four lines (index % 4 + 1), so rows have mixed heights.
        /// Each body's first line is "Scroll history <index>".
        static func seed(_ database: MsgrDatabase) throws(MsgrStorageError) {
            guard isActive else { return }
            let store = ConversationStore(database: database)
            let start = Int64(
                ConversationFixture.artboardNow(calendar: UITestLaunchMode.fixtureCalendar).timeIntervalSince1970 * 1000
            )
            for index in 0 ..< historyCount {
                try store.insertMessage(NewMessage(
                    id: "scroll-history-\(index)", conversationID: ConversationFixture.conversationID,
                    timestamp: start + Int64(index), body: body(index: index),
                    direction: .incoming
                ))
            }
        }

        static func body(index: Int) -> String {
            let extra = (0 ..< index % 4).map { "line \($0 + 2) of message \(index)" }
            return (["Scroll history \(index)"] + extra).joined(separator: "\n")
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
