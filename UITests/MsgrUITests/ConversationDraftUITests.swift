import XCTest

/// MSGR-4.26-IOS: unsent composer text survives backing out to the chat list and reopening the same conversation, and
/// never shows in another conversation. Driven on the scroll fixture (`-msgr-ui-test-scroll`), whose store is the real
/// `MessageStore` over the launch's throwaway database and which seeds a second conversation (`scroll-other`). Every
/// wait is a bounded predicate on the composer's own value or an element's existence, never a fixed sleep.
final class ConversationDraftUITests: XCTestCase {
    private static let maraRow = "chat-row-mara-okafor"
    private static let otherRow = "chat-row-scroll-other"

    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: text typed but not sent is back in the input field, exactly, after Back and reopening the conversation.
    @MainActor
    func testDraftSurvivesBackAndReopen() {
        let text = "Unsent draft for Mara"
        let screen = ConversationScrollingScreen.open()
        type(text, into: screen)

        back(screen)
        open(Self.maraRow, in: screen)

        assertComposer(screen, equals: text, "reopening Mara's conversation")
    }

    /// AC2: another conversation's input field does not hold the first conversation's draft, and each conversation
    /// gets back only its own unsent text.
    @MainActor
    func testDraftsDoNotLeakAcrossChats() {
        let maraText = "Draft only for Mara"
        let otherText = "Draft only for the other chat"
        let screen = ConversationScrollingScreen.open()
        type(maraText, into: screen)
        back(screen)

        open(Self.otherRow, in: screen)
        assertComposer(screen, doesNotContain: maraText, "opening the other conversation")
        type(otherText, into: screen)
        back(screen)

        open(Self.maraRow, in: screen)
        assertComposer(screen, equals: maraText, "reopening Mara's conversation")
        assertComposer(screen, doesNotContain: otherText, "reopening Mara's conversation")
        back(screen)

        open(Self.otherRow, in: screen)
        assertComposer(screen, equals: otherText, "reopening the other conversation")
    }

    /// A sent message is not kept as a draft: the reopened composer is empty.
    @MainActor
    func testASentMessageIsNotRestoredAsADraft() {
        let text = "Sent before backing out"
        let screen = ConversationScrollingScreen.open()
        type(text, into: screen)
        screen.app.buttons["conversation-send"].tap()
        assertComposer(screen, doesNotContain: text, "sending")

        back(screen)
        open(Self.maraRow, in: screen)
        let sent = screen.app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: UIWait.standard), "the sent message is not in the conversation")
        assertComposer(screen, doesNotContain: text, "reopening after the send")
    }

    /// MSGR-4.31-IOS: rapid consecutive sends through the real field leave it empty after each one and once every
    /// sent message is in the thread. Asserts the field's VALUE, never the Send button's visibility.
    @MainActor
    func testRapidSendsLeaveTheComposerEmptyAfterEachOne() {
        let bodies = ["Rapid send one", "Rapid send two", "Rapid send three"]
        let screen = ConversationScrollingScreen.open()
        screen.showKeyboard()
        for body in bodies {
            screen.composer.typeText(body)
            screen.app.buttons["conversation-send"].tap()
            assertComposer(screen, doesNotContain: body, "sending \"\(body)\"")
        }
        for body in bodies {
            let sent = screen.app.staticTexts.matching(NSPredicate(format: "label == %@", body)).firstMatch
            XCTAssertTrue(sent.waitForExistence(timeout: UIWait.standard), "\"\(body)\" is not in the conversation")
        }
        for body in bodies {
            assertComposer(screen, doesNotContain: body, "every sent message appeared")
        }
    }

    // MARK: - Helpers

    @MainActor
    private func type(_ text: String, into screen: ConversationScrollingScreen) {
        screen.showKeyboard()
        screen.composer.typeText(text)
        assertComposer(screen, equals: text, "typing")
    }

    @MainActor
    private func back(_ screen: ConversationScrollingScreen, file: StaticString = #filePath, line: UInt = #line) {
        screen.app.buttons["conversation-back"].tap()
        XCTAssertTrue(
            screen.app.buttons[Self.maraRow].waitForExistence(timeout: UIWait.standard),
            "the chat list never came back",
            file: file,
            line: line
        )
    }

    @MainActor
    private func open(
        _ row: String,
        in screen: ConversationScrollingScreen,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let button = screen.app.buttons[row]
        XCTAssertTrue(
            button.waitForExistence(timeout: UIWait.standard),
            "\(row) never appeared",
            file: file,
            line: line
        )
        button.tap()
        XCTAssertTrue(
            screen.composer.waitForExistence(timeout: UIWait.standard),
            "the conversation behind \(row) never showed its composer",
            file: file,
            line: line
        )
    }

    @MainActor
    private func assertComposer(
        _ screen: ConversationScrollingScreen,
        equals text: String,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let holds = NSPredicate(format: "value == %@", text)
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: holds, object: screen.composer)], timeout: 10),
            .completed,
            "after \(note) the composer holds \(String(describing: screen.composer.value)), not \"\(text)\"",
            file: file,
            line: line
        )
    }

    @MainActor
    private func assertComposer(
        _ screen: ConversationScrollingScreen,
        doesNotContain text: String,
        _ note: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let lacks = NSPredicate(format: "NOT (value CONTAINS %@)", text)
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: lacks, object: screen.composer)], timeout: 10),
            .completed,
            "after \(note) the composer holds \(String(describing: screen.composer.value))",
            file: file,
            line: line
        )
    }
}
