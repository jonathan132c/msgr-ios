#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only: the iPad "Chats split view" artboard's data (design/msgr/iPadMain.dc.html, MSGR-32.12-IOS),
    /// written through `ConversationStore` like any other writer. Shared by the XCTests (macOS-hosted and app-hosted)
    /// and the `-msgr-ui-test-chats split` UI-test launch, so they all assert against the same seven chats in three
    /// folders. Compiled out of Release.
    public extension ChatListFixture {
        /// The folders, in their stored order.
        static let splitFolderNames = ["Work", "Family", "Friends"]

        /// The chats filed under each folder, in the order the list shows them (pinned first, then newest first).
        /// Work holds Mara Okafor, Tenants Union and Priya Lal; Family holds Dad and the Family group; Friends holds
        /// Jonas Reyes. Note to Self is unfiled.
        static let splitFolderChatIDs = [
            "Work": ["mara-okafor", "tenants-union", "priya-lal"],
            "Family": ["dad", "family"],
            "Friends": ["jonas-reyes"],
        ]

        /// Every listed chat, in list order: the sidebar's All chats count is its length (7).
        static let splitOrder = [
            "mara-okafor",
            ConversationStore.noteToSelfID,
            "tenants-union",
            "dad",
            "family",
            "jonas-reyes",
            "priya-lal",
        ]

        /// A blocked message request filed under Work: the boundary a folder's and All chats' count must not include.
        static let splitFiledRequestID = "work-request"

        /// Priya Lal's stored draft (the artboard's), which her row previews as "Draft: …".
        static let splitPriyaDraft = "I can cover Thursday if"

        /// Writes folders Work, Family and Friends, the seven chats (Mara Okafor is the only unread one), one pending
        /// request (`requestID`) and a request filed under Work. Call once, on an empty database.
        static func seedSplitView(
            into store: ConversationStore,
            now: Date,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            var folders: [String: String] = [:]
            for name in splitFolderNames {
                folders[name] = try store.createFolder(name: name, createdAt: now).id
            }
            try store.ensureNoteToSelf()
            let clock = SplitClock(now: now, calendar: calendar)
            for chat in splitChats(folders: folders, clock: clock) {
                try store.insertConversation(chat.conversation)
                try store.insertMessage(
                    NewMessage(
                        id: "\(chat.conversation.id)-1", conversationID: chat.conversation.id,
                        timestamp: chat.timestamp, body: chat.body
                    )
                )
            }
            try store.insertMessage(
                NewMessage(
                    id: "note-to-self-1", conversationID: ConversationStore.noteToSelfID,
                    timestamp: clock.at(0, 9, 30), body: "Boarding pass.pdf"
                )
            )
            try seedSplitRequests(into: store, workFolderID: folders["Work"], clock: clock)
        }

        /// One seeded conversation with its one message.
        private struct SplitChat {
            let conversation: NewConversation
            let timestamp: Int64
            let body: String
        }

        /// ms-epoch times `daysAgo` days before `now`, at a wall-clock hour and minute in `calendar`.
        private struct SplitClock {
            let now: Date
            let calendar: Calendar

            func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Int64 {
                let day = calendar.startOfDay(for: now)
                let shifted = calendar.date(byAdding: .day, value: -daysAgo, to: day) ?? day
                let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: shifted) ?? shifted
                return Int64((time.timeIntervalSince1970 * 1000).rounded())
            }
        }

        /// The six chats besides Note to Self, filed under their folders.
        private static func splitChats(folders: [String: String], clock: SplitClock) -> [SplitChat] {
            [
                SplitChat(
                    conversation: NewConversation(
                        id: "mara-okafor", kind: .direct, title: "Mara Okafor", unreadCount: 2, pinned: true,
                        folderID: folders["Work"]
                    ),
                    timestamp: clock.at(0, 14, 6), body: "Call me when you're free"
                ),
                SplitChat(
                    conversation: NewConversation(
                        id: "tenants-union", kind: .group, title: "Tenants Union", folderID: folders["Work"]
                    ),
                    timestamp: clock.at(0, 13, 40), body: "Ines: @you can you bring the sign-in sheet?"
                ),
                SplitChat(
                    conversation: NewConversation(id: "dad", kind: .direct, title: "Dad", folderID: folders["Family"]),
                    timestamp: clock.at(0, 11, 15), body: "Voice message · 0:42"
                ),
                SplitChat(
                    conversation: NewConversation(
                        id: "family", kind: .group, title: "Family", folderID: folders["Family"]
                    ),
                    timestamp: clock.at(1, 19, 20), body: "Sofia sent 6 photos"
                ),
                SplitChat(
                    conversation: NewConversation(
                        id: "jonas-reyes", kind: .direct, title: "Jonas Reyes", folderID: folders["Friends"]
                    ),
                    timestamp: clock.at(1, 8, 45), body: "Free for a quick call?"
                ),
                SplitChat(
                    conversation: NewConversation(
                        id: "priya-lal", kind: .direct, title: "Priya Lal", folderID: folders["Work"],
                        draft: splitPriyaDraft
                    ),
                    timestamp: clock.at(2, 17, 10), body: "Anyone able to swap Thursday?"
                ),
            ]
        }

        /// The pending request the banner shows, and the blocked one filed under Work.
        private static func seedSplitRequests(
            into store: ConversationStore,
            workFolderID: String?,
            clock: SplitClock
        ) throws(MsgrStorageError) {
            try store.insertConversation(
                NewConversation(id: requestID, kind: .direct, title: nil, unreadCount: 1, isMessageRequest: true)
            )
            try store.insertMessage(
                NewMessage(id: "\(requestID)-1", conversationID: requestID, timestamp: clock.at(0, 14, 30), body: "Hi")
            )
            try store.insertConversation(
                NewConversation(
                    id: splitFiledRequestID, kind: .direct, title: nil, unreadCount: 1, folderID: workFolderID,
                    isMessageRequest: true
                )
            )
            // Blocked, so the banner still reads "1 message request" (a blocked request is hidden, never counted in
            // `requestCount`) while the folder and All chats counts still have a filed request to leave out.
            try store.setBlocked(true, conversationID: splitFiledRequestID)
        }
    }
#endif
