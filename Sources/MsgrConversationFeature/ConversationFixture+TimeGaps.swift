#if DEBUG
    import Foundation
    import MsgrStorage

    private struct TimeGapRow {
        let id: String
        let time: (hour: Int, minute: Int)
        let outgoing: Bool
        let body: String
    }

    public extension ConversationFixture {
        // MARK: Time gaps (MSGR-34.2-IOS)

        /// Mara's four time-gap messages on the artboard day, oldest first: 1 min, 25 min and 3 h apart.
        static let timeGapFirstID = "mara-okafor-gap-1000"
        static let timeGapSecondID = "mara-okafor-gap-1001"
        static let timeGapThirdID = "mara-okafor-gap-1026"
        static let timeGapFourthID = "mara-okafor-gap-1326"
        /// The labels above the first and the fourth message at `artboardNow` (14:07): both are today.
        static let timeGapFirstLabel = "Today \u{00B7} 10:00"
        static let timeGapFourthLabel = "Today \u{00B7} 13:26"

        /// MSGR-34.2-IOS (`-msgr-ui-test-chats conversation-time-gaps`): Mara's direct conversation with only these
        /// four messages: an incoming one at 10:00, an outgoing one at 10:01 (the default gap), an incoming one at
        /// 10:26 (25 min later: 12 pt) and an outgoing one at 13:26 (3 h later: 20 pt below a "Today · 13:26" label).
        /// The first also has its label ("Today · 10:00"). No system row, no typing indicator.
        static func seedTimeGaps(
            conversations: ConversationStore,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            try conversations.insertConversation(
                NewConversation(id: conversationID, kind: .direct, title: title, recipientAci: peerAci)
            )
            for row in timeGapRows {
                try conversations.insertMessage(
                    NewMessage(
                        id: row.id,
                        conversationID: conversationID,
                        timestamp: milliseconds(at(calendar, hour: row.time.hour, minute: row.time.minute)),
                        body: row.body,
                        senderAci: row.outgoing ? nil : peerAci,
                        direction: row.outgoing ? .outgoing : .incoming,
                        status: row.outgoing ? .read : nil
                    )
                )
            }
        }

        private static var timeGapRows: [TimeGapRow] {
            [
                TimeGapRow(id: timeGapFirstID, time: (10, 0), outgoing: false, body: "Morning. Did the draft go out?"),
                TimeGapRow(id: timeGapSecondID, time: (10, 1), outgoing: true, body: "Not yet, checking it now."),
                TimeGapRow(id: timeGapThirdID, time: (10, 26), outgoing: false, body: "Any news on the draft?"),
                TimeGapRow(
                    id: timeGapFourthID,
                    time: (13, 26),
                    outgoing: true,
                    body: "Sent it over, check your inbox."
                ),
            ]
        }
    }
#endif
