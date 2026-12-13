#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrStorage

    /// DEBUG builds only (MSGR-33.7-IOS): `-msgr-ui-test-screenshot-warning` with `-msgr-ui-test-chats conversation` or
    /// `group` seeds two peers whose primary devices allow screenshots, never reaching a server:
    /// - Mara (`ConversationFixture.peerAci`) and Ines Vidal (`GroupInfoFixture.inesAci`) get a stored flag of true,
    ///   written through the production `PeerProfileStore` (`ConversationFixture.seedPeerScreenshotFlag`);
    /// - Group info's roster is then read FROM THE STORE (`GroupStore.info`, mapped by the production
    ///   `LiveConversationMessaging.info`) instead of the in-memory fixture's members, so the flag travels
    ///   store → snapshot → `GroupInfoMember` → tile exactly as live. Every other group value stays the fixture's.
    /// The existing launches are unchanged: without the argument nobody allows screenshots.
    extension UITestLaunchMode {
        static let screenshotWarningArgument = "-msgr-ui-test-screenshot-warning"

        static func screenshotWarningRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(screenshotWarningArgument)
        }

        /// The peer-profile seeds of a launch, in order: Mara's contact profile, then the screenshot flags (which must
        /// come last: they re-record Mara's profile under their own key).
        static func seedPeerProfiles(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            try seedContactProfile(into: database, arguments: arguments)
            try seedScreenshotWarning(into: database, arguments: arguments)
        }

        /// Seeds Mara's and Ines's flags after the conversation and group seeds.
        static func seedScreenshotWarning(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            guard screenshotWarningRequested(arguments: arguments) else { return }
            try ConversationFixture.seedPeerScreenshotFlag(
                aci: ConversationFixture.peerAci,
                name: ConversationFixture.title,
                database: database
            )
            try ConversationFixture.seedPeerScreenshotFlag(
                aci: GroupInfoFixture.inesAci,
                name: "Ines Vidal",
                database: database
            )
        }

        /// The group fixture's roster read from the store for this launch, or nil (the in-memory fixture's members)
        /// without the argument or when the store cannot answer.
        static func screenshotWarningMembers(
            database: LaunchDatabase,
            arguments: [String]
        ) -> [GroupInfoMember]? {
            guard screenshotWarningRequested(arguments: arguments), let base = URL(string: "https://msgr.example"),
                  let snapshot = try? GroupStore(database: database.database()).info(
                      conversationID: GroupInfoFixture.conversationID,
                      localAci: GroupInfoFixture.ownAci
                  )
            else { return nil }
            return LiveConversationMessaging.info(snapshot, baseURL: base).members
        }
    }
#endif
