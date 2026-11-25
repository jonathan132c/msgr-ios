import XCTest

/// MSGR-4.29-IOS: opening a conversation from the chat list lands at the bottom — including when rows size in AFTER
/// the open's follow. The DEBUG images history (`-msgr-ui-test-scroll images`: the 84-message scroll fixture with
/// stored photos among its newest rows) lays each photo out as its small placeholder first, then decrypts it and swaps
/// in the scaled photo. Every assertion reads measured frames (`ConversationTree` / `ConversationLayout`) after the
/// screen has settled — never whether a scroll was requested, never an element merely existing.
final class ConversationOpenScrollingUITests: XCTestCase {
    static let newest = ConversationScrollingScreen.newest
    /// A photo still showing its placeholder (the 44 pt minimum around a 28 pt icon) is at most this tall; the
    /// fixture's 320 × 240 photo scaled into a bubble is well over it.
    static let photoPlaceholderCeiling: CGFloat = 80

    override func setUp() {
        continueAfterFailure = false
    }

    /// Waits on the photos' growth measured in their own frames, then asserts the newest message fully visible above
    /// the composer in the settled layout, with no new-messages pill (MSGR-21.5-IOS: opening never shows it).
    @MainActor
    func testOpeningAConversationWithAsyncSizingImagesLandsAtTheBottom() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-scroll", "images",
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let screen = ConversationScrollingScreen(app: app)
        XCTAssertTrue(
            screen.body(Self.newest).waitForExistence(timeout: 10),
            "the images history's newest message never appeared"
        )
        let photos = waitForPhotosToSizeIn(app).map(\.integral)
        let layout = screen.settled("the photos sizing in after the open")
        XCTAssertLessThanOrEqual(
            layout.list.maxY,
            layout.composerBar.minY + 1,
            "the list overlaps the composer: \(layout.summary)"
        )
        let newest = layout.visible[Self.newest]
        XCTAssertNotNil(
            newest,
            "the newest message is not fully visible after photos sized in (\(photos)): \(layout.summary)"
        )
        XCTAssertLessThanOrEqual(
            newest?.maxY ?? .infinity,
            layout.composerBar.minY + 1,
            "the newest message runs under the composer after photos sized in (\(photos)): \(layout.summary)"
        )
        XCTAssertFalse(
            app.descendants(matching: .any)["conversation-new-messages"].exists,
            "opening a conversation showed the new-messages pill"
        )
    }

    /// The laid-out photos' frames once at least one is laid out and every one has grown past its placeholder, read
    /// from the message list's own subtree (`ConversationTree`), bounded by `UIWait.standard`; fails with the last
    /// frames seen.
    @MainActor
    private func waitForPhotosToSizeIn(_ app: XCUIApplication) -> [CGRect] {
        let deadline = Date().addingTimeInterval(UIWait.standard)
        var last: [CGRect] = []
        while Date() < deadline {
            guard let root = ConversationTree.messageList(in: app) else {
                RunLoop.current.run(until: Date().addingTimeInterval(ConversationScrollingScreen.failedSnapshotPause))
                continue
            }
            last = ConversationTree.nodes(root).filter { $0.identifier == "attachment-photo" }.map(\.frame)
            if !last.isEmpty, last.allSatisfy({ $0.height > Self.photoPlaceholderCeiling }) {
                return last
            }
        }
        XCTFail("the photos never sized in: \(last.map(\.integral))")
        return last
    }
}
