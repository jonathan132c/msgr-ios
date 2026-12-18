#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrStorage

    /// DEBUG builds only (MSGR-33.7-IOS): the seed behind `-msgr-ui-test-chats screenshot-dot`.
    ///
    /// Mara's flag is written through the production store write — her key learned, then one fetch recorded with
    /// `screenshotsAllowed: true` — so the chat list, the header and the contact profile read it through the real
    /// snapshot SQL, never a view-level stub. The Tenants Union group is seeded too (never a dot), and Group info's
    /// roster is the in-memory fixture with one flagged member and one unflagged one (`GroupInfoFixture
    /// .screenshotDotInfo`).
    extension UITestLaunchMode {
        /// The group conversation of `-msgr-ui-test-chats group` (with MSGR-6.5-IOS's Add members' 1:1 chats when
        /// `-msgr-ui-test-add-members` asks) and of `screenshot-dot`; nothing for any other fixture.
        static func seedGroupFixture(
            into database: MsgrDatabase,
            fixture: ChatsFixture?,
            arguments: [String]
        ) throws(MsgrStorageError) {
            guard fixture == .group || fixture == .screenshotDot else { return }
            try GroupInfoFixture.seed(
                groups: GroupStore(database: database),
                conversations: ConversationStore(database: database),
                now: ConversationFixture.artboardNow(calendar: fixtureCalendar)
            )
            if fixture == .group {
                try seedAddMembersPeople(into: database, arguments: arguments)
            }
        }

        /// Flags Mara after `seedContactProfile` (its fetch would otherwise record her without the flag).
        static func seedScreenshotDot(into database: MsgrDatabase, fixture: ChatsFixture?) throws(MsgrStorageError) {
            guard fixture == .screenshotDot else { return }
            try ConversationFixture.seedFlaggedPeer(database: database)
        }
    }
#endif
