import XCTest

/// MSGR-23.16-IOS AC1: over the Stories fixture (accepted direct chats with Mara Okafor, Jonas Reyes, Dad and Priya
/// Lal), New custom list creates Close friends with Mara and Jonas; the Send to card then shows "Close friends" /
/// "Custom list · 2 people" as a full-height row between My story and Tenants Union, and Post reaches exactly the two.
/// A UI-test launch never reaches the network, so "reaches" is read from the DEBUG recorder (`stories-probe-posted`),
/// which resolves the list through the production path (stored members, then the accepted / unblocked filter); the
/// envelope-level proof is StoryListPostTests. Every wait returns as soon as its condition holds.
final class StoryListUITests: XCTestCase {
    private static let mara = "00000000-0000-4000-8000-000000000011"
    private static let jonas = "00000000-0000-4000-8000-000000000012"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCloseFriendsWithTwoPeopleIsAListRowAndPostingReachesOnlyThem() {
        let screen = StoryComposerScreen.openComposer()
        let app = screen.app

        let newList = app.buttons["story-composer-new-list"]
        XCTAssertTrue(newList.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(newList.label, "New custom list")
        newList.tap()

        let save = app.buttons["story-list-editor-save"]
        XCTAssertTrue(save.waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(save.isEnabled, "Save waits for a name and a pick")
        person("Mara Okafor", in: app).tap()
        person("Jonas Reyes", in: app).tap()
        screen.expect("both people are picked") {
            self.person("Mara Okafor", in: app).isSelected && self.person("Jonas Reyes", in: app).isSelected
        }
        let name = app.textFields["story-list-editor-name"]
        name.tap()
        name.typeText("Close friends")
        screen.expectEnabled(save)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: UIWait.standard), "Save closes the editor")

        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'story-composer-audience-list-'"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        let listID = row.identifier.replacingOccurrences(of: "story-composer-audience-list-", with: "")
        XCTAssertFalse(listID.isEmpty)
        screen.expectLabel(row, "Close friends, Custom list · 2 people")
        screen.expect("the row is laid out at least 48 pt tall (\(row.frame.height) pt)") { row.frame.height >= 48 }
        let myStory = app.buttons["story-composer-audience-my-story"]
        let group = app.buttons["story-composer-audience-group-\(StoryComposerScreen.tenantsUnion)"]
        XCTAssertGreaterThanOrEqual(row.frame.minY, myStory.frame.maxY, "the list row follows My story")
        XCTAssertLessThanOrEqual(row.frame.maxY, group.frame.minY, "the list row precedes the group rows")
        XCTAssertTrue(row.isSelected, "the new list is selected")

        myStory.tap()
        screen.expect("My story is selected") { myStory.isSelected && !row.isSelected }
        row.tap()
        screen.expect("Close friends is selected") { row.isSelected && !myStory.isSelected }

        screen.type("Moving day")
        screen.post.tap()
        screen.expectClosed()
        screen.expectLabel(
            screen.element("stories-probe-posted"),
            "Moving day|#3E6B14|display|none|list:\(listID):\(Self.mara),\(Self.jonas)"
        )
    }

    /// One row of the editor's People card, by the person's name.
    private func person(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "story-list-editor-person")
            .matching(NSPredicate(format: "label == %@", name)).firstMatch
    }
}
