#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrStorage

    /// DEBUG-only (MSGR-8.8-IOS): `-msgr-ui-test-calls history` seeds the UI-test launch's throwaway database with call
    /// history in Mara Okafor's conversation (`ConversationFixture`, created when the chats fixture did not): a missed
    /// voice call, a missed video call and a completed outgoing voice call of 2:26, written through
    /// `MessageStore.recordCall` like the production recorder, so each missed call also gets its conversation row.
    /// Never built in Release.
    enum UITestCallHistoryFixture {
        static let argument = "-msgr-ui-test-calls"
        static let missedVoiceID = "fixture-call-missed-voice"
        static let missedVideoID = "fixture-call-missed-video"
        static let completedID = "fixture-call-completed"

        static func isRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return false
            }
            return arguments[index + 1] == "history"
        }

        /// Seeds `database` when the launch asked for it, dated around the conversation fixture's clock.
        static func seedIfRequested(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            guard isRequested(arguments: arguments) else { return }
            try seed(into: database, now: ConversationFixture.artboardNow(calendar: UITestLaunchMode.fixtureCalendar))
        }

        static func seed(into database: MsgrDatabase, now: Date) throws(MsgrStorageError) {
            let conversations = ConversationStore(database: database)
            let messages = MessageStore(database: database)
            let existing = try messages.directConversationSummary(aci: ConversationFixture.peerAci)
            if existing == nil {
                try conversations.insertConversation(
                    NewConversation(
                        id: ConversationFixture.conversationID,
                        kind: .direct,
                        title: ConversationFixture.title,
                        recipientAci: ConversationFixture.peerAci
                    )
                )
            }
            let base = Int64(now.timeIntervalSince1970 * 1000)
            let minute: Int64 = 60000
            let records = [
                CallHistoryRecord(
                    callId: completedID,
                    peerAci: ConversationFixture.peerAci,
                    direction: .outgoing,
                    video: false,
                    startedAt: base - 120 * minute,
                    connectedAt: base - 120 * minute + 5000,
                    endedAt: base - 120 * minute + 151_000,
                    outcome: .completed
                ),
                CallHistoryRecord(
                    callId: missedVoiceID,
                    peerAci: ConversationFixture.peerAci,
                    direction: .incoming,
                    video: false,
                    startedAt: base - 60 * minute,
                    outcome: .missed
                ),
                CallHistoryRecord(
                    callId: missedVideoID,
                    peerAci: ConversationFixture.peerAci,
                    direction: .incoming,
                    video: true,
                    startedAt: base - 30 * minute,
                    outcome: .missed
                ),
            ]
            for record in records {
                try messages.recordCall(record)
            }
        }
    }
#endif
