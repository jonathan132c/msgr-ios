#if DEBUG
    import Foundation

    extension UITestLaunchMode {
        /// `-msgr-ui-test-store-mute` (MSGR-32.5-IOS): the conversation's messaging is the storage-backed
        /// `UITestConversationMessaging`, so the info inspector's Mute writes `conversations.muted` exactly as the
        /// live path does and the tile reads the stored flag back. The other `-msgr-ui-test-chats group` launches keep
        /// the Noop messaging. Only ever read in a UI-test launch.
        static let storeMuteArgument = "-msgr-ui-test-store-mute"

        static func storeMuteRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(storeMuteArgument)
        }
    }
#endif
