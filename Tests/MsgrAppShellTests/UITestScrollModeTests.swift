#if DEBUG
    @testable import MsgrAppShell
    import XCTest

    /// MSGR-4.13-IOS: `-msgr-ui-test-scroll mixed` selects the relayout fixture while the bare argument (MSGR-4.11 /
    /// 4.12's plain history) keeps meaning what it meant, and the composer's event texts are exactly the ones the UI
    /// regressions type.
    final class UITestScrollModeTests: XCTestCase {
        func testTheWordAfterTheScrollArgumentIsTheMode() {
            let mode = UITestConversationMessaging.mode(arguments:)
            XCTAssertEqual(mode(["-msgr-ui-test-scroll", "mixed"]), "mixed")
            XCTAssertNil(mode(["app", "-msgr-ui-test-scroll"]), "a bare argument")
            XCTAssertNil(
                mode(["-msgr-ui-test-scroll", "-msgr-ui-test-chats", "x"]),
                "the next launch argument is not a mode"
            )
            XCTAssertNil(mode(["-msgr-ui-test-chats", "conversation"]))
        }

        func testTheEventTextsAreTheOnesTheUITestsSend() {
            XCTAssertEqual(UITestConversationMessaging.Event(rawValue: "ui-test-event typing"), .typing)
            XCTAssertEqual(UITestConversationMessaging.Event(rawValue: "ui-test-event typing-stop"), .typingStopped)
            XCTAssertEqual(UITestConversationMessaging.Event(rawValue: "ui-test-event status"), .status)
            XCTAssertEqual(UITestConversationMessaging.Event(rawValue: "ui-test-event attachment"), .attachment)
            XCTAssertNil(UITestConversationMessaging.Event(rawValue: "Scroll sent 0"), "an ordinary text is sent")
        }
    }
#endif
