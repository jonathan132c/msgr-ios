import XCTest

/// MSGR-4.16-IOS: a user folder chip's options menu (design/msgr/FolderMenu.dc.html) through the production chat
/// list and `FolderStore`, on the DEBUG-only seeded launch (`-msgr-ui-test-chats folders`: Work with 6 chats, Family
/// with 3) in a throwaway encrypted database. No server is reachable.
///
/// Layout claims are measured from frames, never inferred from an element existing; every wait is bounded and on the
/// element's own appearance or disappearance, never a fixed sleep. The undo window is injected
/// (`-msgr-ui-test-folder-undo-window 600`, MSGR-11.51-IOS) so Undo is always the explicit action and can never race
/// the expiry; the production 5 s window and its expiry stay pinned by FolderStoreTests and ChatFolderDeleteUITests.
///
/// The open menu is modal (VoiceOver stays inside it), so the chip row is measured and its selection read before
/// the menu opens and after it closes.
final class ChatFolderChipMenuUITests: XCTestCase {
    private static let undoWindowSeconds = 600
    private static let menuItems = [
        ("folder-menu-edit", "Edit folder"),
        ("folder-menu-reorder", "Reorder folders"),
        ("folder-menu-delete", "Delete folder"),
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1: a 0.6 s press on Work opens its menu and selects nothing

    @MainActor
    func testLongPressOnWorkOpensTheMenuWithoutSelecting() {
        let app = Self.launch()
        let work = app.buttons["chip-folder-Work"]
        let chip = work.frame
        let rows = Self.rowIDs(in: app)
        XCTAssertTrue(app.buttons["chip-all"].isSelected)

        work.press(forDuration: 0.6)

        let menu = Self.element("folder-menu", in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "a 0.6 s press on Work opened no menu")
        let title = app.staticTexts["folder-menu-title"]
        let count = app.staticTexts["folder-menu-count"]
        XCTAssertEqual(title.label, "Work")
        XCTAssertEqual(count.label, "6 chats")
        var above = count.frame.maxY
        XCTAssertLessThan(title.frame.minY, count.frame.minY, "the count is not under the name")
        for (identifier, label) in Self.menuItems {
            let item = app.buttons[identifier]
            XCTAssertTrue(item.exists, "no \(label)")
            XCTAssertEqual(item.label, label)
            XCTAssertGreaterThanOrEqual(item.frame.height, 44, "\(label) is shorter than 44 pt")
            XCTAssertGreaterThanOrEqual(item.frame.minY, above - 1, "\(label) is out of the artboard's order")
            above = item.frame.maxY
        }
        // Anchored below the chip, starting at its leading edge, inside the screen.
        XCTAssertGreaterThanOrEqual(menu.frame.minY, chip.maxY, "the menu is not below the Work chip")
        XCTAssertEqual(menu.frame.minX, chip.minX, accuracy: 2, "the menu does not start under the Work chip")
        XCTAssertEqual(menu.frame.width, 232, accuracy: 1)
        XCTAssertGreaterThanOrEqual(menu.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(menu.frame.maxX, app.frame.maxX, "the menu runs off the screen")
        XCTAssertLessThanOrEqual(menu.frame.maxY, app.frame.maxY, "the menu runs off the screen")

        Self.tapScrim(in: app)

        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "the scrim did not close the menu")
        XCTAssertTrue(app.buttons["chip-all"].isSelected, "the long press changed the selected chip")
        XCTAssertFalse(work.isSelected, "the long press also selected Work")
        XCTAssertEqual(Self.rowIDs(in: app), rows, "the long press filtered the list")
    }

    // MARK: - AC2: a tap selects Family and opens nothing

    @MainActor
    func testTapSelectsFamilyWithoutOpeningTheMenu() {
        let app = Self.launch()
        let family = app.buttons["chip-folder-Family"]

        family.tap()

        XCTAssertTrue(Self.waitForRowCount(3, in: app), "Family's three chats are not listed")
        XCTAssertTrue(family.isSelected, "the tap did not select Family")
        XCTAssertFalse(app.buttons["chip-all"].isSelected)
        XCTAssertFalse(Self.element("folder-menu", in: app).exists, "a plain tap opened the folder menu")
    }

    // MARK: - AC3: All and Unread are built in: a long press opens nothing

    @MainActor
    func testLongPressOnBuiltInChipsOpensNothing() {
        let app = Self.launch()
        let menu = Self.element("folder-menu", in: app)

        for identifier in ["chip-all", "chip-unread"] {
            let chip = app.buttons[identifier]
            chip.press(forDuration: 0.6)
            // Bounded: the menu would be up well within this if the press opened one.
            XCTAssertFalse(menu.waitForExistence(timeout: 2), "a long press on \(identifier) opened a folder menu")
            XCTAssertTrue(chip.isHittable, "\(identifier) is covered after its long press")
        }
        XCTAssertFalse(Self.element("folder-menu-scrim", in: app).exists)
    }

    // MARK: - AC4: the scrim closes the menu and changes nothing else

    @MainActor
    func testTappingTheScrimClosesTheMenu() {
        let app = Self.launch()
        let rows = Self.rowIDs(in: app)
        let menu = Self.openMenu("Work", in: app)
        XCTAssertTrue(Self.element("folder-menu-scrim", in: app).exists, "no scrim behind the menu")

        Self.tapScrim(in: app)

        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "the scrim did not close the menu")
        XCTAssertTrue(app.buttons["chip-folder-Work"].exists, "the scrim removed Work")
        XCTAssertTrue(app.buttons["chip-all"].isSelected, "the scrim changed the selected chip")
        XCTAssertFalse(app.buttons["chip-folder-Work"].isSelected)
        XCTAssertFalse(app.staticTexts["delete-folder-title"].exists, "the scrim opened the delete sheet")
        XCTAssertFalse(Self.element("folders-toast", in: app).exists, "the scrim deleted a folder")
        XCTAssertFalse(app.staticTexts["title-chat-folders"].exists, "the scrim left the chat list")
        XCTAssertEqual(Self.rowIDs(in: app), rows, "the scrim changed the list")
    }

    // MARK: - AC5: Delete folder -> the sheet -> deleted, chats kept in All, toast, Undo in place

    @MainActor
    func testDeleteFolderFromTheMenuAndUndo() {
        let app = Self.launch()
        let allRows = Self.rowIDs(in: app)
        XCTAssertFalse(allRows.isEmpty)
        Self.openMenu("Work", in: app)

        app.buttons["folder-menu-delete"].tap()

        let title = app.staticTexts["delete-folder-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Delete folder raised no confirmation")
        XCTAssertEqual(title.label, "Delete \"Work\"?")
        XCTAssertEqual(app.buttons["delete-folder-confirm"].label, "Delete folder")
        XCTAssertEqual(app.buttons["delete-folder-cancel"].label, "Cancel")
        XCTAssertFalse(Self.element("folder-menu", in: app).exists, "the menu stayed up under the sheet")

        app.buttons["delete-folder-confirm"].tap()

        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "the sheet stayed up")
        XCTAssertTrue(app.buttons["chip-folder-Work"].waitForNonExistence(timeout: 5), "Work's chip is still shown")
        XCTAssertTrue(app.buttons["chip-all"].isSelected)
        XCTAssertTrue(Self.waitForRowCount(allRows.count, in: app), "All lost chats")
        XCTAssertEqual(Self.rowIDs(in: app), allRows, "Work's conversations did not stay under All")
        let toast = Self.element("folders-toast", in: app)
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "no Undo toast")
        XCTAssertEqual(app.staticTexts["folders-toast-text"].label, "Deleted \"Work\". Chats kept in All.")
        let undo = app.buttons["folders-undo"]
        XCTAssertEqual(undo.label, "Undo")
        XCTAssertGreaterThanOrEqual(undo.frame.width, 44)
        XCTAssertGreaterThanOrEqual(undo.frame.height, 44)
        XCTAssertGreaterThan(toast.frame.midY, app.frame.midY, "the toast is not at the bottom of the list")

        undo.tap()

        let work = app.buttons["chip-folder-Work"]
        XCTAssertTrue(work.waitForExistence(timeout: 5), "Undo did not bring Work's chip back")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5), "Undo left the toast")
        XCTAssertLessThan(
            work.frame.minX,
            app.buttons["chip-folder-Family"].frame.minX,
            "Work did not return to its old place before Family"
        )
        work.tap()
        XCTAssertTrue(Self.waitForRowCount(6, in: app), "the restored chip does not list Work's six chats")
    }

    // MARK: - Edit folder and Reorder folders push the Chat folders screen

    @MainActor
    func testEditAndReorderOpenTheChatFoldersScreen() {
        let app = Self.launch()
        for identifier in ["folder-menu-edit", "folder-menu-reorder"] {
            let menu = Self.openMenu("Work", in: app)

            app.buttons[identifier].tap()

            XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "\(identifier) left the menu up")
            XCTAssertTrue(
                app.staticTexts["title-chat-folders"].waitForExistence(timeout: 5),
                "\(identifier) did not open Chat folders"
            )
            app.buttons["folders-back"].tap()
            XCTAssertTrue(app.buttons["chip-folder-Work"].waitForExistence(timeout: 5))
        }
    }

    // MARK: - AC6: the menu VoiceOver reaches (via the chip's Folder options action) passes an accessibility audit

    /// XCUITest has no public API to invoke a SwiftUI custom accessibility action, so the action itself — that a user
    /// folder chip exposes "Folder options" (All and Unread do not) and that performing it opens `folder-menu`
    /// without selecting — is pinned by FolderChipActionTests through the chat list's accessibility tree. This audits
    /// the menu that action opens: its elements are described, hit-testable and correctly traited.
    @MainActor
    func testTheOpenMenuPassesAnAccessibilityAudit() throws {
        let app = Self.launch()
        Self.openMenu("Work", in: app)

        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait]) { issue in
            // Judge only the menu (the chat list behind it is covered by its own suites).
            !(issue.element?.identifier.hasPrefix("folder-menu") ?? false)
        }
    }

    // MARK: - Helpers

    @MainActor
    private static func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "folders"]
        app.launchArguments += ["-msgr-ui-test-folder-undo-window", String(undoWindowSeconds)]
        app.launch()
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        XCTAssertTrue(app.buttons["chip-folder-Family"].waitForExistence(timeout: 10), "the folder chips never loaded")
        XCTAssertTrue(app.buttons["chat-row-note-to-self"].waitForExistence(timeout: 10), "the chats never loaded")
        return app
    }

    /// Opens `name`'s menu with the 0.6 s press and returns the menu.
    @discardableResult
    @MainActor
    private static func openMenu(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["chip-folder-\(name)"].press(forDuration: 0.6)
        let menu = element("folder-menu", in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "\(name)'s menu never opened")
        return menu
    }

    /// Taps the dimmed screen low on the list, well clear of the menu card and above the tab bar.
    @MainActor
    private static func tapScrim(in app: XCUIApplication) {
        let menu = element("folder-menu", in: app)
        let y = max(menu.frame.maxY + 40, app.frame.height * 0.75)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width / 2, dy: y))
            .tap()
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
