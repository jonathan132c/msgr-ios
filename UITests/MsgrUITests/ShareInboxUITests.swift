import XCTest

/// MSGR-28.4-IOS AC1, the app half of a share: what the share extension handed over arrives in the chosen chat's
/// composer. The launch seeds the throwaway store with ONE pending share exactly as the extension's `ShareOutbox`
/// writes it (`-msgr-ui-test-share text|image`, DEBUG-only `UITestLaunchMode+Share`): a link in a `pending_shares`
/// row, or the fixture photo sealed into the encrypted attachment store with its key in the row. The app's production
/// drain (`ShareInbox` in `MainTabView`) must then open Mara's conversation by itself and place the link in the
/// composer, or the photo in the attachment preview. The system share sheet half (Photos / Safari → msgr → picker) is
/// docs/manual-tests.md's MSGR-28.4-IOS attended demo; its embedding is `make extension-check`.
final class ShareInboxUITests: XCTestCase {
    private static let link = "https://example.org/shared-from-safari"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testASharedLinkOpensTheChosenChatWithTheLinkInItsComposer() {
        let app = Self.launch(share: "text")

        Self.assertOpenedMarasConversation(app)
        let composer = Self.element("conversation-composer", in: app)
        XCTAssertTrue(composer.waitForExistence(timeout: UIWait.standard), "the composer never appeared")
        let placed = NSPredicate(format: "value CONTAINS %@", Self.link)
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: placed, object: composer)], timeout: 10),
            .completed,
            "the shared link never reached the composer (value: \(String(describing: composer.value)))"
        )
    }

    @MainActor
    func testASharedPhotoOpensTheChosenChatWithThePhotoReadyToSend() {
        let app = Self.launch(share: "image")

        Self.assertOpenedMarasConversation(app)
        // The preview's root identifier is inherited by its controls (AppearanceWalkthroughUITests), so Send is found
        // by its label within it.
        let send = app.buttons.matching(identifier: "attachment-preview").matching(
            NSPredicate(format: "label == 'Send'")
        ).firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the shared photo was not offered with a Send")
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(share: String) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-share", share,
        ])
    }

    @MainActor
    private static func assertOpenedMarasConversation(
        _ app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let title = element("conversation-title", in: app)
        XCTAssertTrue(
            title.waitForExistence(timeout: 15), "the share did not open its conversation", file: file, line: line
        )
        XCTAssertEqual(title.label, "Mara Okafor", file: file, line: line)
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
