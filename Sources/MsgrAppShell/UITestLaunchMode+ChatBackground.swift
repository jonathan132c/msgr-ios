#if DEBUG
    import Foundation
    import MsgrConversationFeature

    extension UITestLaunchMode {
        /// `-msgr-ui-test-chat-background-pick` (MSGR-29.2-IOS): the change-chat-background flow's Choose photo picks
        /// the fixture photo instead of presenting the out-of-process photo picker, and the conversation's messaging
        /// is the storage-backed `UITestConversationMessaging`, so the pick is stripped and stored exactly like a live
        /// one. Only ever read in a UI-test launch.
        static let chatBackgroundPickArgument = "-msgr-ui-test-chat-background-pick"

        static func chatBackgroundPickRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(chatBackgroundPickArgument)
        }

        /// Installs `ChatBackgroundUITestPick.photo` when the launch asks for it; every other launch leaves it nil.
        @MainActor
        static func installChatBackgroundPick(arguments: [String] = ProcessInfo.processInfo.arguments) {
            ChatBackgroundUITestPick.photo = chatBackgroundPickRequested(arguments: arguments)
                ? UITestFixtureMedia.photo()
                : nil
        }
    }
#endif
