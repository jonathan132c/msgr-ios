import XCTest

/// MSGR-4.15-IOS: deleting a chat folder from the Chat folders screen (design/msgr/Folders.dc.html) through the
/// production view and `FolderStore`, on the DEBUG-only seeded launch (`-msgr-ui-test-chats folders`: Work with 6
/// chats, Family with 3) in a throwaway encrypted database. No server is reachable. Layout claims are measured from
/// frames; every wait is bounded and on the element's own appearance or disappearance, never a fixed sleep.
final class ChatFolderDeleteUITests: XCTestCase {
    private static let confirmBody = "The folder is removed. Its chats stay in All chats."

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1: Delete <name> on user folders only, 44 pt

    @MainActor
    func testEveryUserFolderHasADeleteActionAndTheFixedRowsHaveNone() {
        let app = Self.openFolders(Self.launch())

        XCTAssertTrue(app.staticTexts["title-chat-folders"].exists)
        for identifier in ["folders-fixed-all", "folders-fixed-unread", "folders-row-Work", "folders-row-Family"] {
            XCTAssertTrue(Self.element(identifier, in: app).exists, identifier)
        }
        XCTAssertTrue(app.buttons["folders-create"].exists, "no Create folder")
        for name in ["Work", "Family"] {
            let delete = app.buttons["folders-delete-\(name)"]
            XCTAssertTrue(delete.exists, "\(name) has no Delete action")
            XCTAssertEqual(delete.label, "Delete \(name)")
            XCTAssertGreaterThanOrEqual(delete.frame.width, 44, "Delete \(name) is narrower than 44 pt")
            XCTAssertGreaterThanOrEqual(delete.frame.height, 44, "Delete \(name) is shorter than 44 pt")
            let row = Self.element("folders-row-\(name)", in: app)
            XCTAssertEqual(delete.frame.midY, row.frame.midY, accuracy: 8, "Delete \(name) is not on its row")
        }
        XCTAssertFalse(app.buttons["Delete All chats"].exists, "All chats can be deleted")
        XCTAssertFalse(app.buttons["Delete Unread"].exists, "Unread can be deleted")
        XCTAssertEqual(Self.element("folders-fixed-all", in: app).descendants(matching: .button).count, 0)
        XCTAssertEqual(Self.element("folders-fixed-unread", in: app).descendants(matching: .button).count, 0)
    }

    // MARK: - AC2: the sheet, and Cancel changes nothing

    @MainActor
    func testDeleteWorkShowsTheSheetAndCancelKeepsWork() {
        let app = Self.openFolders(Self.launch())

        app.buttons["folders-delete-Work"].tap()

        let title = app.staticTexts["delete-folder-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "the confirmation sheet never opened")
        XCTAssertEqual(title.label, "Delete \"Work\"?")
        XCTAssertEqual(app.staticTexts["delete-folder-body"].label, Self.confirmBody)
        let confirm = app.buttons["delete-folder-confirm"]
        let cancel = app.buttons["delete-folder-cancel"]
        XCTAssertEqual(confirm.label, "Delete folder")
        XCTAssertEqual(cancel.label, "Cancel")
        for button in [confirm, cancel] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, button.identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, button.identifier)
        }
        XCTAssertLessThan(title.frame.minY, confirm.frame.minY)
        XCTAssertLessThan(confirm.frame.minY, cancel.frame.minY, "Delete folder is not above Cancel")

        cancel.tap()

        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Cancel did not close the sheet")
        XCTAssertEqual(Self.element("folders-row-Work", in: app).label, "Work, 6 chats", "Cancel changed Work")
        XCTAssertFalse(Self.element("folders-toast", in: app).exists, "Cancel showed the Undo toast")
        app.buttons["folders-back"].tap()
        let chip = app.buttons["chip-folder-Work"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "Work's chip is gone after Cancel")
        chip.tap()
        XCTAssertTrue(Self.waitForRowCount(6, in: app), "Work no longer lists its six chats after Cancel")
    }

    // MARK: - AC3: confirm deletes; chats stay under All; the toast

    @MainActor
    func testConfirmRemovesWorksRowAndChipKeepsItsChatsAndShowsTheToast() {
        let app = Self.launch()
        let allRows = Self.rowIDs(in: app)
        XCTAssertFalse(allRows.isEmpty)
        XCTAssertTrue(Self.openFolders(app).buttons["folders-delete-Work"].exists)

        Self.deleteWork(in: app)

        XCTAssertTrue(
            Self.element("folders-row-Work", in: app).waitForNonExistence(timeout: 5),
            "Work's row is still shown"
        )
        let toast = Self.element("folders-toast", in: app)
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "no Undo toast")
        XCTAssertEqual(app.staticTexts["folders-toast-text"].label, "Deleted \"Work\"")
        let undo = app.buttons["folders-undo"]
        XCTAssertEqual(undo.label, "Undo")
        XCTAssertGreaterThanOrEqual(undo.frame.width, 44)
        XCTAssertGreaterThanOrEqual(undo.frame.height, 44)
        XCTAssertGreaterThan(
            toast.frame.minY,
            app.buttons["folders-create"].frame.minY,
            "the toast is not below Create folder"
        )

        app.buttons["folders-back"].tap()
        XCTAssertTrue(app.buttons["chip-all"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["chip-folder-Work"].waitForNonExistence(timeout: 5), "Work's chip is still shown")
        XCTAssertTrue(Self.waitForRowCount(allRows.count, in: app), "All lost chats")
        XCTAssertEqual(Self.rowIDs(in: app), allRows, "the deletion removed a chat from All")
    }

    @MainActor
    func testDeletingTheSelectedChipFallsBackToAll() {
        let app = Self.launch()
        app.buttons["chip-folder-Work"].tap()
        XCTAssertTrue(Self.waitForRowCount(6, in: app))
        XCTAssertTrue(app.buttons["chip-folder-Work"].isSelected)

        Self.deleteWork(in: Self.openFolders(app))
        XCTAssertTrue(Self.element("folders-row-Work", in: app).waitForNonExistence(timeout: 5))
        app.buttons["folders-back"].tap()

        let all = app.buttons["chip-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertTrue(all.isSelected, "All is not selected after the selected folder was deleted")
    }

    // MARK: - AC5: Undo restores Work first with its six chats

    @MainActor
    func testUndoReturnsWorkFirstWithItsSixChats() {
        let app = Self.openFolders(Self.launch())
        Self.deleteWork(in: app)
        let undo = app.buttons["folders-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no Undo")

        undo.tap()

        let work = Self.element("folders-row-Work", in: app)
        XCTAssertTrue(work.waitForExistence(timeout: 5), "Undo did not bring Work back")
        XCTAssertEqual(work.label, "Work, 6 chats", "Work came back without its six chats")
        XCTAssertLessThan(
            work.frame.minY,
            Self.element("folders-row-Family", in: app).frame.minY,
            "Work did not return to the first place"
        )
        XCTAssertGreaterThan(work.frame.minY, Self.element("folders-fixed-unread", in: app).frame.minY)
        XCTAssertTrue(Self.element("folders-toast", in: app).waitForNonExistence(timeout: 5), "Undo left the toast")

        app.buttons["folders-back"].tap()
        let chip = app.buttons["chip-folder-Work"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "Work's chip did not come back")
        XCTAssertLessThan(chip.frame.minX, app.buttons["chip-folder-Family"].frame.minX)
        chip.tap()
        XCTAssertTrue(Self.waitForRowCount(6, in: app), "the restored chip does not list Work's six chats")
    }

    // MARK: - AC6: after 5 s the deletion stands and Undo goes

    @MainActor
    func testTheToastGoesAfterFiveSecondsAndTheDeletionStands() {
        let app = Self.openFolders(Self.launch())
        Self.deleteWork(in: app)
        let toast = Self.element("folders-toast", in: app)
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "no Undo toast")

        // The window is 5 s of real time here; wait on the toast's own disappearance, bounded well above it.
        XCTAssertTrue(toast.waitForNonExistence(timeout: 10), "the Undo toast outlived its window")

        XCTAssertFalse(app.buttons["folders-undo"].exists, "Undo is still offered")
        XCTAssertFalse(Self.element("folders-row-Work", in: app).exists, "the deletion did not stand")
        XCTAssertEqual(Self.element("folders-row-Family", in: app).label, "Family, 3 chats")
    }

    // MARK: - Helpers

    @MainActor
    private static func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "folders"]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        XCTAssertTrue(app.buttons["chip-edit-folders"].waitForExistence(timeout: 10), "no Edit folders button")
        XCTAssertTrue(app.buttons["chat-row-note-to-self"].waitForExistence(timeout: 10), "the chats never loaded")
        return app
    }

    @discardableResult
    @MainActor
    private static func openFolders(_ app: XCUIApplication) -> XCUIApplication {
        app.buttons["chip-edit-folders"].tap()
        XCTAssertTrue(app.staticTexts["title-chat-folders"].waitForExistence(timeout: 5), "Chat folders never opened")
        XCTAssertTrue(element("folders-row-Family", in: app).waitForExistence(timeout: 5), "the folders never loaded")
        return app
    }

    /// Delete Work, then Delete folder on the sheet.
    @MainActor
    private static func deleteWork(in app: XCUIApplication) {
        app.buttons["folders-delete-Work"].tap()
        let confirm = app.buttons["delete-folder-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "the confirmation sheet never opened")
        confirm.tap()
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @MainActor
    private static func rowQuery(in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-row-'"))
    }

    @MainActor
    private static func rowIDs(in app: XCUIApplication) -> Set<String> {
        Set(rowQuery(in: app).allElementsBoundByIndex.map(\.identifier))
    }

    @MainActor
    private static func waitForRowCount(_ count: Int, in app: XCUIApplication) -> Bool {
        let predicate = NSPredicate { object, _ in
            (object as? XCUIElementQuery)?.count == count
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: rowQuery(in: app))
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }
}
