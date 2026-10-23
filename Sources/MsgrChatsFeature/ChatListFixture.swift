#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only: the Main artboard's chat list (design/msgr/Main.dc.html) as seed data, written through
    /// `ConversationStore` like any other writer. Shared by the XCTests and the `-msgr-ui-test-chats` UI-test launch,
    /// so both assert against the same seven conversations. Compiled out of Release.
    ///
    /// Times are built in the given calendar relative to `now` (`artboardNow`, a Wednesday at 15:00), so the labels
    /// read exactly as the artboard: 14:06, Pinned, 13:40, 11:15, Yesterday, Yesterday, Mon. Mara Okafor and Note to
    /// Self are both pinned (Mara newer, so first); only Mara is unread. Messages go in through `insertMessage`, so the
    /// v4 trigger sets every `last_message_at`.
    public enum ChatListFixture {
        /// The conversation ids, in the order the list shows them.
        public static let artboardOrder = [
            "mara-okafor",
            ConversationStore.noteToSelfID,
            "tenants-union",
            "dad",
            "family",
            "jonas-reyes",
            "priya-lal",
        ]

        /// The pending message request's id (seeded only with `includeRequest`).
        public static let requestID = "request-unknown"

        /// Wednesday 7 October 2026, 15:00 in `calendar`'s time zone.
        public static func artboardNow(calendar: Calendar) -> Date {
            date(calendar, day: 7, hour: 15, minute: 0)
        }

        /// Writes folders Work and Family, the seven artboard conversations and (when `includeRequest`) one message
        /// request into `store`. Call once, on an empty database.
        public static func seedArtboard(
            into store: ConversationStore,
            now: Date,
            calendar: Calendar,
            includeRequest: Bool
        ) throws(MsgrStorageError) {
            _ = try store.createFolder(name: "Work", createdAt: now)
            let family = try store.createFolder(name: "Family", createdAt: now)
            try store.ensureNoteToSelf()
            let clock = SeedClock(now: now, calendar: calendar)

            for seed in seeds(familyFolderID: family.id, clock: clock) {
                try store.insertConversation(seed.conversation)
                try store.insertMessage(seed.message)
            }
            try store.insertMessage(
                NewMessage(
                    id: "note-to-self-1",
                    conversationID: ConversationStore.noteToSelfID,
                    timestamp: clock.at(0, 9, 30),
                    body: "Boarding pass.pdf"
                )
            )
            if includeRequest {
                try store.insertConversation(
                    NewConversation(id: requestID, kind: .direct, title: nil, unreadCount: 1, isMessageRequest: true)
                )
                try store.insertMessage(
                    NewMessage(
                        id: "\(requestID)-1",
                        conversationID: requestID,
                        timestamp: clock.at(0, 14, 30),
                        body: "Hi"
                    )
                )
            }
        }

        /// The Chat folders artboard's folders (design/msgr/Folders.dc.html, MSGR-4.18-IOS): Work then Family.
        public static let foldersNames = ["Work", "Family"]

        /// How many chats the Chat folders artboard files under each folder: Work 6, Family 3.
        public static let foldersCounts = ["Work": 6, "Family": 3]

        /// Writes the Chat folders artboard (MSGR-4.18-IOS): folders Work and Family, six conversations filed under
        /// Work and three under Family, plus the boundaries a count must not include — an unfiled conversation and a
        /// message request filed under Work (requests are never listed, so never counted). Call once, on an empty
        /// database. Separate from `seedArtboard`, whose Work and Family (0 and 1 chats) the chat-list tests pin.
        public static func seedFolders(into store: ConversationStore, now: Date) throws(MsgrStorageError) {
            let work = try store.createFolder(name: "Work", createdAt: now)
            let family = try store.createFolder(name: "Family", createdAt: now)
            try store.ensureNoteToSelf()
            let workChats = ["Ana Duarte", "Ben Okoro", "Chloe Park", "Dev Team", "Eli Moss", "Fern Abara"]
            for (index, title) in workChats.enumerated() {
                try store.insertConversation(
                    NewConversation(id: "work-\(index + 1)", kind: .direct, title: title, folderID: work.id)
                )
            }
            for (index, title) in ["Mum", "Dad", "Sofia"].enumerated() {
                try store.insertConversation(
                    NewConversation(id: "family-\(index + 1)", kind: .direct, title: title, folderID: family.id)
                )
            }
            try store.insertConversation(NewConversation(id: "unfiled", kind: .direct, title: "Jonas Reyes"))
            try store.insertConversation(
                NewConversation(
                    id: "work-request",
                    kind: .direct,
                    title: nil,
                    folderID: work.id,
                    isMessageRequest: true
                )
            )
        }

        /// One seeded conversation and its one message.
        private struct Seed {
            let conversation: NewConversation
            let message: NewMessage

            init(_ conversation: NewConversation, at timestamp: Int64, _ body: String, kind: MessageKind = .text) {
                self.conversation = conversation
                message = NewMessage(
                    id: "\(conversation.id)-1",
                    conversationID: conversation.id,
                    timestamp: timestamp,
                    body: body,
                    kind: kind
                )
            }
        }

        /// ms-epoch times `daysAgo` days before `now`, at a wall-clock hour and minute in `calendar`.
        private struct SeedClock {
            let now: Date
            let calendar: Calendar

            func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Int64 {
                let day = calendar.startOfDay(for: now)
                let shifted = calendar.date(byAdding: .day, value: -daysAgo, to: day) ?? day
                let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: shifted) ?? shifted
                return Int64((time.timeIntervalSince1970 * 1000).rounded())
            }
        }

        /// The six artboard conversations besides Note to Self.
        private static func seeds(familyFolderID: String, clock: SeedClock) -> [Seed] {
            [
                Seed(
                    NewConversation(
                        id: "mara-okafor",
                        kind: .direct,
                        title: "Mara Okafor",
                        unreadCount: 2,
                        pinned: true
                    ),
                    at: clock.at(0, 14, 6),
                    "Call me when you're free"
                ),
                Seed(
                    NewConversation(id: "tenants-union", kind: .group, title: "Tenants Union"),
                    at: clock.at(0, 13, 40),
                    "Ines: @you can you bring the sign-in sheet?"
                ),
                Seed(
                    NewConversation(id: "dad", kind: .direct, title: "Dad"),
                    at: clock.at(0, 11, 15),
                    "Voice message · 0:42"
                ),
                Seed(
                    NewConversation(id: "family", kind: .group, title: "Family", folderID: familyFolderID),
                    at: clock.at(1, 19, 20),
                    "Sofia sent 6 photos"
                ),
                Seed(
                    NewConversation(id: "jonas-reyes", kind: .direct, title: "Jonas Reyes"),
                    at: clock.at(1, 8, 45),
                    "Missed voice call",
                    kind: .system
                ),
                Seed(
                    NewConversation(
                        id: "priya-lal",
                        kind: .direct,
                        title: "Priya Lal",
                        draft: "I can cover Thursday if"
                    ),
                    at: clock.at(2, 17, 10),
                    "See you Thursday?"
                ),
            ]
        }

        private static func date(_ calendar: Calendar, day: Int, hour: Int, minute: Int) -> Date {
            let components = DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute)
            guard let date = calendar.date(from: components) else {
                preconditionFailure("the artboard date is valid in every Gregorian calendar")
            }
            return date
        }
    }
#endif
