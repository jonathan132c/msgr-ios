#if DEBUG
    @testable import MsgrAppShell
    import MsgrChatsFeature
    import XCTest

    /// MSGR-11.51-IOS: `-msgr-ui-test-folder-undo-window <seconds>` sets the Chat folders Undo window of a
    /// DEBUG UI-test launch, so the delete UI tests never race the production 5 s; anything else leaves the
    /// production window.
    final class UITestFolderUndoWindowTests: XCTestCase {
        func testTheWordAfterTheArgumentIsTheWindowInSeconds() {
            let window = UITestLaunchMode.folderUndoWindow(arguments:)
            XCTAssertEqual(window(["app", "-msgr-ui-test-folder-undo-window", "600"]), .seconds(600))
            XCTAssertEqual(
                window(["-msgr-ui-test-folder-undo-window", "3", "-msgr-ui-test-chats", "folders"]),
                .seconds(3)
            )
        }

        func testWithoutAUsableValueTheProductionWindowStands() {
            let window = UITestLaunchMode.folderUndoWindow(arguments:)
            XCTAssertNil(window(["app", "-msgr-ui-test-chats", "folders"]), "no argument")
            XCTAssertNil(window(["app", "-msgr-ui-test-folder-undo-window"]), "a bare argument")
            XCTAssertNil(window(["-msgr-ui-test-folder-undo-window", "0"]), "a zero window")
            XCTAssertNil(window(["-msgr-ui-test-folder-undo-window", "-5"]), "a negative window")
            XCTAssertNil(window(["-msgr-ui-test-folder-undo-window", "soon"]), "not a number")
            XCTAssertEqual(FolderStore.undoWindow, .seconds(5), "the production window changed")
        }
    }
#endif
