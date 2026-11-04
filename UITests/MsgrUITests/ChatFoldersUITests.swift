import XCTest

/// MSGR-4.18-IOS: the Chat folders screen (design/msgr/Folders.dc.html) through the production view, on the DEBUG-only
/// seeded launch (`-msgr-ui-test-chats folders`: Work with 6 chats, Family with 3) in a throwaway encrypted database —
/// pinned with `-msgr-ui-test-store <uuid>` where a test relaunches to read what was stored. No server is reachable.
/// Layout claims are measured from frames, never inferred from an element existing.
final class ChatFoldersUITests: XCTestCase {
    private static let intro = "Drag to reorder. Deleting a folder never deletes the chats in it."

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1: Edit folders opens Chat folders

    @MainActor
    func testEditFoldersButtonOpensChatFolders() {
        let app = Self.launch()

        let edit = app.buttons["chip-edit-folders"]
        XCTAssertTrue(edit.exists, "the chip row has no Edit folders button")
        XCTAssertEqual(edit.label, "Edit folders")
        XCTAssertGreaterThanOrEqual(edit.frame.width, 44)
        XCTAssertGreaterThanOrEqual(edit.frame.height, 44)
        XCTAssertFalse(app.buttons["chip-new-folder"].exists, "New folder is still in the chip row")

        edit.tap()

        let title = app.staticTexts["title-chat-folders"]
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "Chat folders never opened")
        XCTAssertEqual(title.label, "Chat folders")
        let back = app.buttons["folders-back"]
        XCTAssertEqual(back.label, "Back to chats")
        XCTAssertEqual(Self.element("folders-intro", in: app).label, Self.intro)
        XCTAssertLessThan(back.frame.minY, Self.element("folders-intro", in: app).frame.minY)

        back.tap()
        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard),
            "Back to chats did not return"
        )
    }

    // MARK: - AC2: rows, counts, fixed rows first, 44 pt actions

    @MainActor
    func testFixedRowsComeFirstAndUserFoldersShowTheirCounts() {
        let app = Self.openFolders(Self.launch())

        let all = Self.element("folders-fixed-all", in: app)
        let unread = Self.element("folders-fixed-unread", in: app)
        let work = Self.element("folders-row-Work", in: app)
        let family = Self.element("folders-row-Family", in: app)
        XCTAssertEqual(all.label, "All chats, Always first, can't be removed")
        XCTAssertEqual(unread.label, "Unread, Built-in filter, can't be removed")
        XCTAssertEqual(work.label, "Work, 6 chats")
        XCTAssertEqual(family.label, "Family, 3 chats")

        XCTAssertLessThan(all.frame.minY, unread.frame.minY, "All chats is not first")
        XCTAssertLessThan(unread.frame.minY, work.frame.minY)
        XCTAssertLessThan(work.frame.minY, family.frame.minY)

        for fixed in ["All chats", "Unread"] {
            XCTAssertFalse(app.buttons["Edit \(fixed)"].exists, "\(fixed) has an Edit action")
            XCTAssertFalse(
                app.descendants(matching: .any)["Reorder \(fixed)"].exists,
                "\(fixed) has a reorder handle"
            )
            XCTAssertFalse(app.buttons["Delete \(fixed)"].exists, "\(fixed) has a Delete action")
        }
        XCTAssertEqual(all.descendants(matching: .button).count, 0)
        XCTAssertEqual(unread.descendants(matching: .button).count, 0)

        for identifier in ["folders-back", "folders-edit-Work", "folders-edit-Family", "folders-create"] {
            let action = app.buttons[identifier]
            XCTAssertTrue(action.exists, identifier)
            XCTAssertGreaterThanOrEqual(action.frame.width, 44, identifier)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44, identifier)
        }
        // MSGR-11.50-IOS: the drag handle is not announced as a button (it has no default action; VoiceOver moves a
        // folder through its Move up / Move down actions), but it keeps its label and its 44 pt square.
        for identifier in ["folders-reorder-Work", "folders-reorder-Family"] {
            XCTAssertFalse(app.buttons[identifier].exists, "\(identifier) is announced as a button")
            let handle = Self.element(identifier, in: app)
            XCTAssertTrue(handle.exists, identifier)
            XCTAssertGreaterThanOrEqual(handle.frame.width, 44, identifier)
            XCTAssertGreaterThanOrEqual(handle.frame.height, 44, identifier)
        }
        XCTAssertEqual(Self.element("folders-reorder-Work", in: app).label, "Reorder Work")
        XCTAssertEqual(app.buttons["folders-edit-Work"].label, "Edit Work")
        // MSGR-11.50-IOS: the plus glyph is decorative, so Create folder reads exactly its title.
        XCTAssertEqual(app.buttons["folders-create"].label, "Create folder")
        // The rows themselves (not their text blocks) are at least 44 pt: measured as the pitch between rows.
        XCTAssertGreaterThanOrEqual(unread.frame.minY - all.frame.minY, 44, "the All chats row")
        XCTAssertGreaterThanOrEqual(family.frame.minY - work.frame.minY, 44, "the Work row")
    }

    // MARK: - AC3: reorder

    @MainActor
    func testDraggingWorksHandleBelowFamilyReordersAndPersists() {
        let store = UUID().uuidString
        let app = Self.openFolders(Self.launch(store: store))
        let all = Self.element("folders-fixed-all", in: app)
        let unread = Self.element("folders-fixed-unread", in: app)
        let allTop = all.frame.minY
        let unreadTop = unread.frame.minY

        // The List's long-press drag is timing-bound on a slow simulator (the hosted nightly dropped it once with
        // the rows unmoved), so re-press up to three times, probing after each, before the layout is judged.
        let moved: @MainActor () -> Bool = {
            Self.element("folders-row-Work", in: app).frame.minY
                > Self.element("folders-row-Family", in: app).frame.minY
        }
        for _ in 0 ..< 3 where !moved() {
            let handle = Self.element("folders-reorder-Work", in: app)
            let family = Self.element("folders-row-Family", in: app)
            handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 1.0,
                thenDragTo: family.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.4))
            )
            _ = Self.wait("Work is displayed below Family", timeout: UIWait.probe, moved)
        }

        XCTAssertTrue(moved(), "the drag did not move Work below Family")
        XCTAssertEqual(all.frame.minY, allTop, accuracy: 1, "All chats moved")
        XCTAssertEqual(unread.frame.minY, unreadTop, accuracy: 1, "Unread moved")
        XCTAssertLessThan(unread.frame.minY, Self.element("folders-row-Family", in: app).frame.minY)

        app.buttons["folders-back"].tap()
        XCTAssertTrue(app.buttons["chip-folder-Work"].waitForExistence(timeout: UIWait.standard))
        XCTAssertLessThan(
            app.buttons["chip-folder-Family"].frame.minX,
            app.buttons["chip-folder-Work"].frame.minX,
            "the chip row did not follow the reorder"
        )

        // The stored order survives a relaunch onto the same store.
        app.terminate()
        let relaunched = Self.openFolders(Self.launch(store: store))
        XCTAssertLessThan(
            Self.element("folders-row-Family", in: relaunched).frame.minY,
            Self.element("folders-row-Work", in: relaunched).frame.minY,
            "the reorder was not stored"
        )
    }

    // MARK: - AC4: rename and create through the name sheet

    @MainActor
    func testEditWorkRenamesTheFolderItsChipAndItsChats() {
        let store = UUID().uuidString
        let app = Self.openFolders(Self.launch(store: store))

        app.buttons["folders-edit-Work"].tap()
        XCTAssertTrue(
            app.navigationBars["Edit Work"].waitForExistence(timeout: UIWait.standard),
            "the name sheet never opened"
        )
        let field = app.textFields["new-folder-name"]
        XCTAssertEqual(field.value as? String, "Work", "the sheet is not prefilled with the folder's name")
        Self.replaceText(in: field, with: "Projects")
        app.buttons["new-folder-create"].tap()

        let projects = Self.element("folders-row-Projects", in: app)
        XCTAssertTrue(projects.waitForExistence(timeout: UIWait.standard), "the renamed row never appeared")
        XCTAssertEqual(projects.label, "Projects, 6 chats", "the renamed folder lost its chats")
        XCTAssertFalse(Self.element("folders-row-Work", in: app).exists)

        app.buttons["folders-back"].tap()
        let chip = app.buttons["chip-folder-Projects"]
        XCTAssertTrue(chip.waitForExistence(timeout: UIWait.standard), "the chip row did not follow the rename")
        XCTAssertFalse(app.buttons["chip-folder-Work"].exists)
        chip.tap()
        XCTAssertTrue(Self.waitForRowCount(6, in: app), "the renamed chip does not list Work's six chats")

        app.terminate()
        let relaunched = Self.launch(store: store)
        XCTAssertTrue(
            relaunched.buttons["chip-folder-Projects"].waitForExistence(timeout: UIWait.standard),
            "the rename was lost"
        )
    }

    @MainActor
    func testCreateFolderAddsARowAndAChip() {
        let app = Self.openFolders(Self.launch())

        app.buttons["folders-create"].tap()
        XCTAssertTrue(
            app.navigationBars["New folder"].waitForExistence(timeout: UIWait.standard),
            "the name sheet never opened"
        )
        let field = app.textFields["new-folder-name"]
        field.tap()
        field.typeText("Errands")
        app.buttons["new-folder-create"].tap()

        let errands = Self.element("folders-row-Errands", in: app)
        XCTAssertTrue(errands.waitForExistence(timeout: UIWait.standard), "the new folder never appeared")
        XCTAssertEqual(errands.label, "Errands, 0 chats")
        XCTAssertGreaterThan(errands.frame.minY, Self.element("folders-row-Family", in: app).frame.minY)

        app.buttons["folders-back"].tap()
        XCTAssertTrue(
            app.buttons["chip-folder-Errands"].waitForExistence(timeout: UIWait.standard),
            "no chip for the new folder"
        )
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(store: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "folders"]
        if let store {
            app.launchArguments += ["-msgr-ui-test-store", store]
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        XCTAssertTrue(app.buttons["chip-edit-folders"].waitForExistence(timeout: 10), "no Edit folders button")
        return app
    }

    @MainActor
    private static func openFolders(_ app: XCUIApplication) -> XCUIApplication {
        app.buttons["chip-edit-folders"].tap()
        XCTAssertTrue(
            app.staticTexts["title-chat-folders"].waitForExistence(timeout: UIWait.standard),
            "Chat folders never opened"
        )
        XCTAssertTrue(
            element("folders-row-Family", in: app).waitForExistence(timeout: UIWait.standard),
            "the folders never loaded"
        )
        return app
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Selects the field's text and types over it.
    @MainActor
    private static func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
    }

    /// Waits on `condition` re-evaluated by XCTest's predicate polling, bounded by `UIWait.standard`.
    @MainActor
    private static func wait(
        _ description: String,
        timeout: TimeInterval = UIWait.standard,
        _ condition: @escaping @MainActor () -> Bool
    ) -> Bool {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        expectation.expectationDescription = description
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private static func waitForRowCount(_ count: Int, in app: XCUIApplication) -> Bool {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-row-'"))
        let predicate = NSPredicate { object, _ in
            (object as? XCUIElementQuery)?.count == count
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: rows)
        return XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
    }
}
