#if DEBUG
    @testable import MsgrAppShell
    import XCTest

    /// MSGR-29.3-IOS: the chat-background UI-test arguments — the real-picker launch and the one-shot write failure
    /// both get the storage-backed messaging, only inside a UI-test launch, and the armed failure is taken once.
    final class ChatBackgroundLaunchModeTests: XCTestCase {
        private static let active = ["-msgr-ui-test-keychain", "registered"]

        func testTheLibraryLaunchUsesTheStoreButNotTheFixturePicker() {
            let arguments = Self.active + ["-msgr-ui-test-chat-background-library"]

            XCTAssertTrue(UITestLaunchMode.chatBackgroundLibraryRequested(arguments: arguments))
            XCTAssertTrue(UITestLaunchMode.chatBackgroundStoreRequested(arguments: arguments))
            XCTAssertFalse(UITestLaunchMode.chatBackgroundPickRequested(arguments: arguments))
        }

        func testTheFailOutcomeIsReadOnlyWithItsValue() {
            let fail = Self.active + ["-msgr-ui-test-chat-background-outcome", "fail"]
            XCTAssertTrue(UITestLaunchMode.chatBackgroundFailureRequested(arguments: fail))
            XCTAssertTrue(UITestLaunchMode.chatBackgroundStoreRequested(arguments: fail))

            let other = Self.active + ["-msgr-ui-test-chat-background-outcome", "success"]
            XCTAssertFalse(UITestLaunchMode.chatBackgroundFailureRequested(arguments: other))
            let bare = Self.active + ["-msgr-ui-test-chat-background-outcome"]
            XCTAssertFalse(UITestLaunchMode.chatBackgroundFailureRequested(arguments: bare))
        }

        func testNothingIsReadOutsideAUITestLaunch() {
            let arguments = [
                "-msgr-ui-test-chat-background-library",
                "-msgr-ui-test-chat-background-outcome", "fail",
            ]

            XCTAssertFalse(UITestLaunchMode.chatBackgroundStoreRequested(arguments: arguments))
        }

        func testTheArmedFailureIsTakenOnce() {
            let failure = UITestChatBackgroundFailure()
            XCTAssertFalse(failure.take())

            failure.arm()

            XCTAssertTrue(failure.take())
            XCTAssertFalse(failure.take(), "the armed failure failed a second write")
        }
    }
#endif
