#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrProtocol
    import MsgrStorage

    /// MSGR-33.10-IOS: `-msgr-ui-test-screenshot-lock direct|group` launches the seeded Conversation artboard
    /// (`-msgr-ui-test-chats conversation`, Mara) or the Group artboard (`-msgr-ui-test-chats group`, Tenants Union)
    /// as a LOCKED chat: Block screenshots is stored OFF, and the other side's requirement is set through the
    /// production writers — `MessageStore.applyScreenshotPolicy` (the peer's policy, as a received envelope applies
    /// it) for `direct`, `GroupStore.save` (the admins' flag, as a refresh stores it) for `group`. Everything else is
    /// the ordinary store-backed launch, so the card, the chat-list row and "Turn on Block screenshots" run the real
    /// code over the real storage; the seeded message bodies stay stored (the lock only hides them). Compiled out of
    /// Release.
    extension UITestLaunchMode {
        static let screenshotLockArgument = "-msgr-ui-test-screenshot-lock"

        enum ScreenshotLock: String {
            case direct
            case group
        }

        static func screenshotLock(arguments: [String] = ProcessInfo.processInfo.arguments) -> ScreenshotLock? {
            guard let index = arguments.firstIndex(of: screenshotLockArgument), arguments.indices.contains(index + 1)
            else { return nil }
            return ScreenshotLock(rawValue: arguments[index + 1])
        }

        /// The conversation-messaging seed, then the lock: after `seedConversation` (the chat it locks) and before the
        /// banner / press-probe screenshot preferences, which run later in `database(...)`.
        static func seedMessagingAndScreenshotLock(
            _ database: MsgrDatabase,
            attachmentStore: EncryptedAttachmentStore
        ) throws(MsgrStorageError) {
            try UITestConversationMessaging.seed(database, attachmentStore: attachmentStore)
            try seedScreenshotLock(into: database, arguments: ProcessInfo.processInfo.arguments)
        }

        /// Seeds the lock the launch asks for into `database`; nothing for any other launch.
        static func seedScreenshotLock(
            into database: MsgrDatabase,
            arguments: [String]
        ) throws(MsgrStorageError) {
            guard let lock = screenshotLock(arguments: arguments) else { return }
            let preferences = PreferencesStore(database: database)
            var current = try preferences.read()
            current.blockScreenshots = false
            try preferences.write(current)
            switch lock {
            case .direct:
                try MessageStore(database: database).applyScreenshotPolicy(
                    peerAci: ConversationFixture.peerAci, on: true, timestamp: 1, guid: "ui-test-screenshot-lock",
                    receivedAt: 1
                )
            case .group:
                let groups = GroupStore(database: database)
                guard var record = try groups.group(id: GroupInfoFixture.groupID) else { throw .conversationNotFound }
                record.blockScreenshotters = true
                try groups.save(record)
            }
        }
    }
#endif
