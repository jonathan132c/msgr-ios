#if DEBUG
    import Foundation
    import MsgrConversationFeature

    extension UITestLaunchMode {
        /// `-msgr-ui-test-chat-background-pick` (MSGR-29.2-IOS): the change-chat-background picker offers a fixture
        /// photo as a selectable result, and the conversation's messaging
        /// is the storage-backed `UITestConversationMessaging`, so the pick is stripped and stored exactly like a live
        /// one. Only ever read in a UI-test launch.
        static let chatBackgroundPickArgument = "-msgr-ui-test-chat-background-pick"

        /// `-msgr-ui-test-chat-background-library` (MSGR-29.3-IOS): the storage-backed messaging and the
        /// `conversation-background-image` marker of the pick launch, but the REAL system photo picker, so a UI test
        /// can choose a simulator library photo through the production import.
        static let chatBackgroundLibraryArgument = "-msgr-ui-test-chat-background-library"

        /// `-msgr-ui-test-chat-background-outcome fail` (MSGR-29.3-IOS): the storage-backed messaging's NEXT
        /// `setChatBackground` throws (once), so a UI test can show the failure line and dismiss it.
        static let chatBackgroundOutcomeArgument = "-msgr-ui-test-chat-background-outcome"

        static func chatBackgroundPickRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(chatBackgroundPickArgument)
        }

        static func chatBackgroundLibraryRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            isActive(arguments: arguments) && arguments.contains(chatBackgroundLibraryArgument)
        }

        /// Whether the launch asked the next background write to fail.
        static func chatBackgroundFailureRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard isActive(arguments: arguments), let index = arguments.firstIndex(of: chatBackgroundOutcomeArgument),
                  arguments.indices.contains(index + 1)
            else { return false }
            return arguments[index + 1] == "fail"
        }

        /// Whether a chat-background launch needs the storage-backed messaging.
        static func chatBackgroundStoreRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            chatBackgroundPickRequested(arguments: arguments) || chatBackgroundLibraryRequested(arguments: arguments)
                || chatBackgroundFailureRequested(arguments: arguments)
        }

        /// Installs `ChatBackgroundUITestPick.photo` and the marker when the launch asks for them, and arms the
        /// one-shot write failure; every other launch leaves them off.
        @MainActor
        static func installChatBackgroundPick(arguments: [String] = ProcessInfo.processInfo.arguments) {
            ChatBackgroundUITestPick.photo = chatBackgroundPickRequested(arguments: arguments)
                ? UITestFixtureMedia.photo()
                : nil
            ChatBackgroundUITestPick.exposesMarker = chatBackgroundStoreRequested(arguments: arguments)
            if chatBackgroundFailureRequested(arguments: arguments) {
                UITestChatBackgroundFailure.shared.arm()
            }
        }
    }

    /// MSGR-29.3-IOS: the one-shot failure `-msgr-ui-test-chat-background-outcome fail` arms; the storage-backed
    /// messaging takes it on its next background write. Thread-safe.
    final class UITestChatBackgroundFailure: @unchecked Sendable {
        static let shared = UITestChatBackgroundFailure()

        private let lock = NSLock()
        private var armed = false

        func arm() {
            lock.withLock { armed = true }
        }

        /// Whether the failure was armed; disarms it.
        func take() -> Bool {
            lock.withLock {
                defer { armed = false }
                return armed
            }
        }
    }

    /// The error the armed background write throws.
    struct UITestChatBackgroundWriteFailed: Error {}
#endif
