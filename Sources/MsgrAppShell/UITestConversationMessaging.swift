#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrStorage

    /// Local storage-backed sends for the scrolling UI regressions (`-msgr-ui-test-scroll`, with
    /// `-msgr-ui-test-chats conversation`); never built in Release.
    ///
    /// A UI-test launch builds no DeliveryModel (no socket, no push), so MSGR-4.11-IOS's receive cases are driven
    /// through the composer with two reserved bodies: `/receive <text>` stores `<text>` as an INCOMING message of the
    /// open conversation, and `/receive-other <text>` as an incoming message of the second seeded conversation
    /// (`otherConversationID`). Both are written through `ConversationStore`, the same store the live receive path
    /// writes to, so the screen sees them through the same conversation observation. Any other body is stored as a
    /// sent outgoing message.
    struct UITestConversationMessaging: ConversationMessaging {
        let database: LaunchDatabase

        /// How many history messages the scroll fixture adds after the artboard chat: at least 80 (MSGR-4.12-IOS),
        /// `scroll-history-0` the oldest and `scroll-history-83` the newest.
        static let historyCount = 84
        /// The second seeded conversation (MSGR-4.11-IOS), the target of `/receive-other`.
        static let otherConversationID = "scroll-other"
        static let otherTitle = "Scroll Other"
        /// The other conversation's (made-up) aci; it never reaches the screen.
        static let otherAci = "4d7c2b1a-9e8f-4a6b-8c5d-3e2f1a0b9c8d"
        static let otherSeedBody = "Other conversation seed"
        /// The reserved composer bodies (see the type's documentation).
        static let receivePrefix = "/receive "
        static let receiveOtherPrefix = "/receive-other "

        static var isActive: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll")
        }

        /// Seeds `historyCount` incoming messages of one to four lines (index % 4 + 1), so rows have mixed heights,
        /// then the second conversation `otherConversationID` with one incoming message.
        /// Each history body's first line is "Scroll history <index>".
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
            try store.insertConversation(NewConversation(
                id: otherConversationID, kind: .direct, title: otherTitle, recipientAci: otherAci
            ))
            try store.insertMessage(NewMessage(
                id: "scroll-other-seed", conversationID: otherConversationID,
                timestamp: start - 60000, body: otherSeedBody, direction: .incoming
            ))
        }

        static func body(index: Int) -> String {
            let extra = (0 ..< index % 4).map { "line \($0 + 2) of message \(index)" }
            return (["Scroll history \(index)"] + extra).joined(separator: "\n")
        }

        func sendText(conversationID: String, body: String, quoteMessageID _: String?) async throws {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if body.hasPrefix(Self.receiveOtherPrefix) {
                let text = String(body.dropFirst(Self.receiveOtherPrefix.count))
                try receive(text, in: Self.otherConversationID, at: now)
                return
            }
            if body.hasPrefix(Self.receivePrefix) {
                try receive(String(body.dropFirst(Self.receivePrefix.count)), in: conversationID, at: now)
                return
            }
            let store = try MessageStore(database: database.database())
            let id = try store.insertOutgoing(conversationID: conversationID, body: body, quote: nil, timestamp: now)
            try store.markSent(messageID: id)
        }

        /// Stores `text` as the newest incoming message of `conversationID`, id `scroll-received-<ms>`.
        private func receive(_ text: String, in conversationID: String, at timestamp: Int64) throws {
            let store = try ConversationStore(database: database.database())
            try store.insertMessage(NewMessage(
                id: "scroll-received-\(timestamp)", conversationID: conversationID,
                timestamp: timestamp, body: text, direction: .incoming
            ))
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
        /// MSGR-8.3-IOS: the fixture call presentation (`UITestCallFixture`); nothing leaves the device.
        func startVoiceCall(conversationID: String) async throws {
            guard let calls = await MainActor.run(body: { CallPresentation.current }) else { return }
            try await calls.startVoiceCall(conversationID: conversationID)
        }

        /// MSGR-8.4-IOS: the same fixture presentation, with video (scripted camera access, no capture device).
        func startVideoCall(conversationID: String) async throws {
            guard let calls = await MainActor.run(body: { CallPresentation.current }) else { return }
            try await calls.startVideoCall(conversationID: conversationID)
        }
    }
#endif
