#if DEBUG
    import MsgrChatsFeature
    import MsgrStorage

    /// The `-msgr-ui-test-chats split` fixture (MSGR-32.12-IOS): the iPad "Chats split view" artboard's three folders,
    /// seven chats and pending request (`ChatListFixture.seedSplitView`), so the iPad UI pass taps real rows on real
    /// seeded data. Kept in its own file because `UITestLaunchMode.swift` is at its file length limit; its
    /// `seedConversation` switch calls it for `.split`.
    extension UITestLaunchMode {
        static func seedSplitView(into database: MsgrDatabase) throws(MsgrStorageError) {
            let calendar = fixtureCalendar
            try ChatListFixture.seedSplitView(
                into: ConversationStore(database: database),
                now: ChatListFixture.artboardNow(calendar: calendar),
                calendar: calendar
            )
        }
    }
#endif
