import XCTest

/// MSGR-6.5-IOS: Add members (design/msgr/AddMembers.dc.html) on the DEBUG-only seeded launch — the "Tenants Union"
/// group (`-msgr-ui-test-chats group`) plus the artboard's 1:1 chats with Mara Okafor, Dad, Jonas Reyes, Priya Lal
/// (already in the group) and Sofia Okafor and a BLOCKED chat newer than all of them (`-msgr-ui-test-add-members`),
/// read through the same `ConversationStore.recentDirectPeers` the live seam uses. A UI-test launch never reaches a
/// server: the add itself is scripted (`-msgr-ui-test-add-outcome`), and the one-PATCH / key-distribution proof is
/// MsgrProtocolTests' GroupAddMembersTests. Every wait is bounded and waits on the element's own state.
final class AddMembersUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1

    @MainActor
    func testAddMembersIsShownWhenAllMembersMayAdd() {
        let app = Self.openGroupInfo(permission: "members", role: "member")
        let button = Self.scrollTo("group-add-members", in: app)
        XCTAssertTrue(button.exists, "Add members is missing for addMembers = members")
        XCTAssertEqual(button.label, "Add members")
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
    }

    @MainActor
    func testAddMembersIsAbsentForAMemberWhenOnlyAdminsMayAdd() {
        let app = Self.openGroupInfo(permission: "admins", role: "member")
        let header = Self.scrollTo("group-members-title", in: app)
        XCTAssertTrue(header.exists, "the Members section never appeared")
        XCTAssertFalse(Self.element("group-add-members", in: app).exists, "a non-admin was offered Add members")
    }

    // MARK: AC2

    @MainActor
    func testRecentChatsListsTheSeededPeopleNewestFirstWithPriyaDisabled() {
        let app = Self.openAddMembers()

        let order = ["add-mara", "add-dad", "add-jonas", "add-priya"]
        var previousY = -CGFloat.greatestFiniteMagnitude
        for id in order {
            let row = Self.row(id, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "\(id) is missing")
            XCTAssertGreaterThan(row.frame.minY, previousY, "\(id) is out of newest-first order")
            XCTAssertGreaterThanOrEqual(row.frame.height, 64, "\(id) is shorter than 64 pt")
            previousY = row.frame.minY
        }
        XCTAssertEqual(
            Self.row("add-mara", in: app).label,
            "No verification mark. Contact name, Mara Okafor, Messaged today"
        )
        XCTAssertEqual(
            Self.row("add-jonas", in: app).label,
            "No verification mark. Contact name, Jonas Reyes, Messaged yesterday"
        )
        let priya = Self.row("add-priya", in: app)
        XCTAssertEqual(priya.label, "No verification mark. Contact name, Priya Lal, Already in this group")
        XCTAssertEqual(priya.value as? String, "selected")
        XCTAssertFalse(priya.isEnabled, "a member can be picked")
        XCTAssertFalse(Self.row("add-blocked", in: app).exists, "a blocked person was offered")
        XCTAssertEqual(Self.element("add-members-subtitle", in: app).label, "Tenants Union · 248 members")
    }

    // MARK: AC3

    @MainActor
    func testChipsAndTheButtonFollowTheSelection() {
        let app = Self.openAddMembers()
        let add = Self.element("add-members-add", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(add.label, "Select people to add")
        XCTAssertFalse(add.isEnabled, "the empty selection's button is enabled")

        Self.row("add-mara", in: app).tap()
        Self.row("add-jonas", in: app).tap()

        let removeMara = Self.button(labeled: "Remove Mara", in: app)
        let removeJonas = Self.button(labeled: "Remove Jonas", in: app)
        XCTAssertTrue(removeMara.waitForExistence(timeout: UIWait.standard), "no Remove Mara chip")
        XCTAssertTrue(removeJonas.exists, "no Remove Jonas chip")
        XCTAssertGreaterThanOrEqual(removeMara.frame.height, 44, "a chip is under 44 pt")
        Self.wait(add, label: "Add 2 people")
        XCTAssertTrue(add.isEnabled)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        XCTAssertGreaterThanOrEqual(Self.element("add-members-back", in: app).frame.height, 44)

        removeMara.tap()
        Self.wait(add, label: "Add 1 person")
        XCTAssertFalse(Self.button(labeled: "Remove Mara", in: app).exists)
    }

    /// MSGR-27.12-IOS AC3 (UI half; the flat render is NeutralFadeRenderTests): the disabled "Select people to add"
    /// does not react to a press. After tapping it, picking Mara must still reach the row behind it and relabel the
    /// button — so no confirmation sheet (which would cover the list) came up from the tap — and none is on screen.
    @MainActor
    func testTheDisabledSelectPeopleButtonDoesNotReactToAPress() {
        let app = Self.openAddMembers()
        let add = Self.element("add-members-add", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: UIWait.standard))
        XCTAssertEqual(add.label, "Select people to add")
        XCTAssertFalse(add.isEnabled, "the empty selection's button is enabled")

        add.tap()

        let mara = Self.row("add-mara", in: app)
        XCTAssertTrue(mara.isHittable, "something covered the list after the disabled button was pressed")
        mara.tap()
        Self.wait(mara, value: "selected")
        Self.wait(add, label: "Add 1 person")
        XCTAssertFalse(
            Self.element("add-members-confirm-title", in: app).exists,
            "the disabled button's press opened the confirmation"
        )
        XCTAssertFalse(Self.element("add-members-failure", in: app).exists, "the disabled button's press ran an add")
    }

    // MARK: AC4

    @MainActor
    func testJonasPickedInRecentChatsIsPickedInContacts() {
        let app = Self.openAddMembers()
        let jonas = Self.row("add-jonas", in: app)
        XCTAssertTrue(jonas.waitForExistence(timeout: UIWait.standard))
        jonas.tap()
        Self.wait(jonas, value: "selected")

        Self.element("add-members-tab-contacts", in: app).tap()
        XCTAssertTrue(Self.element("add-members-footnote", in: app).waitForExistence(timeout: UIWait.standard))
        let inContacts = Self.row("add-jonas", in: app)
        XCTAssertEqual(inContacts.label, "No verification mark. Contact name, Jonas Reyes, In your contacts")
        XCTAssertEqual(inContacts.value as? String, "selected", "Contacts lost the Recent chats pick")
        XCTAssertEqual(Self.row("add-mara", in: app).value as? String, "not selected")
    }

    @MainActor
    func testTappingTheConfirmationScrimCancelsAndKeepsTheSelection() {
        let app = Self.openAddMembers()
        let mara = Self.row("add-mara", in: app)
        mara.tap()
        Self.wait(mara, value: "selected")
        Self.element("add-members-add", in: app).tap()
        let title = Self.element("add-members-confirm-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard))
        let distanceAboveTitle = (title.frame.minY - app.frame.minY) / 2
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width / 2, dy: distanceAboveTitle))
            .tap()

        XCTAssertTrue(title.waitForNonExistence(timeout: UIWait.standard))
        Self.wait(mara, value: "selected")
    }

    // MARK: AC6 (UI half; the PATCH and key proof is GroupAddMembersTests)

    @MainActor
    func testConfirmingShowsTheDoneStateAndTheTranscriptRow() {
        let app = Self.openAddMembers()
        Self.row("add-mara", in: app).tap()
        Self.row("add-jonas", in: app).tap()
        Self.element("add-members-add", in: app).tap()

        let title = Self.element("add-members-confirm-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "no confirmation sheet")
        XCTAssertEqual(title.label, "Add Mara and Jonas to Tenants Union?")
        XCTAssertEqual(
            Self.element("add-members-confirm-body", in: app).label,
            "Everyone in the group will see that you added them."
        )
        XCTAssertTrue(Self.element("add-members-confirm-cancel", in: app).exists)
        Self.element("add-members-confirm-add", in: app).tap()

        let done = Self.element("add-members-done-title", in: app)
        XCTAssertTrue(done.waitForExistence(timeout: UIWait.standard), "no done state")
        XCTAssertEqual(done.label, "2 people added")
        XCTAssertEqual(
            Self.element("add-members-done-body", in: app).label,
            "The group now shows \"You added Mara and Jonas\"."
        )
        XCTAssertTrue(Self.element("add-members-done-more", in: app).exists, "no Add more people")
        Self.element("add-members-done-back", in: app).tap()

        let back = Self.element("group-back", in: app)
        XCTAssertTrue(back.waitForExistence(timeout: UIWait.standard), "Back to group did not return")
        back.tap()
        let row = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "You added Mara and Jonas"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "the transcript has no system row")
    }

    // MARK: AC7

    @MainActor
    func testA403ShowsOnlyAdminsCopyAndKeepsTheSelection() {
        let app = Self.openAddMembers(extra: ["-msgr-ui-test-add-outcome", "forbidden"])
        Self.row("add-mara", in: app).tap()
        Self.row("add-jonas", in: app).tap()
        Self.element("add-members-add", in: app).tap()
        let confirm = Self.element("add-members-confirm-add", in: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard))
        confirm.tap()

        let failure = Self.element("add-members-failure", in: app)
        XCTAssertTrue(failure.waitForExistence(timeout: UIWait.standard), "no failure shown")
        XCTAssertEqual(failure.label, "Only admins can add members now")
        XCTAssertFalse(Self.element("add-members-retry", in: app).exists, "a 403 offered Retry")
        XCTAssertTrue(Self.button(labeled: "Remove Mara", in: app).exists, "the 403 dropped Mara")
        XCTAssertTrue(Self.button(labeled: "Remove Jonas", in: app).exists, "the 403 dropped Jonas")
        XCTAssertEqual(Self.element("add-members-add", in: app).label, "Add 2 people")
    }

    @MainActor
    func testDeniedContactsShowFindContactsAndNoNumbers() throws {
        let app = Self.openAddMembers(extra: ["-msgr-ui-test-contacts", "denied"])
        Self.element("add-members-tab-contacts", in: app).tap()

        let find = Self.element("add-members-find-contacts", in: app)
        XCTAssertTrue(find.waitForExistence(timeout: UIWait.standard), "Contacts did not show Find contacts")
        XCTAssertEqual(find.label, "Find contacts")
        XCTAssertTrue(Self.element("add-members-contacts-settings", in: app).exists, "no Open Settings")
        let phoneNumber = try NSRegularExpression(pattern: #"\+?\d[\d\s().-]{6,}\d"#)
        for text in app.staticTexts.allElementsBoundByIndex.map(\.label) {
            let range = NSRange(text.startIndex..., in: text)
            XCTAssertNil(phoneNumber.firstMatch(in: text, range: range), "a phone number is on screen: \(text)")
        }
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(_ arguments: [String]) -> XCUIApplication {
        MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group"] + arguments)
    }

    @MainActor
    private static func openGroupInfo(
        permission: String = "members",
        role: String = "admin",
        extra: [String] = []
    ) -> XCUIApplication {
        let app = launch(["-msgr-ui-test-add-members", permission, "-msgr-ui-test-group-role", role] + extra)
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the group's chat row never appeared")
        row.tap()
        let header = element("conversation-group-info", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the group conversation never opened")
        header.tap()
        XCTAssertTrue(element("group-name", in: app).waitForExistence(timeout: 10), "Group info never opened")
        return app
    }

    @MainActor
    private static func openAddMembers(extra: [String] = []) -> XCUIApplication {
        let app = openGroupInfo(extra: extra)
        let button = scrollTo("group-add-members", in: app)
        XCTAssertTrue(button.exists, "no Add members button")
        button.tap()
        XCTAssertTrue(element("add-members-title", in: app).waitForExistence(timeout: 10), "Add members never opened")
        return app
    }

    /// Swipes Group info up (at most 6 times) until `identifier` is hittable; returns it either way.
    @MainActor
    private static func scrollTo(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let target = element(identifier, in: app)
        for _ in 0 ..< 6 where !(target.exists && target.isHittable) {
            app.swipeUp()
        }
        return target
    }

    /// The button whose accessibility LABEL is `label` (the chips carry their own identifiers).
    @MainActor
    private static func button(labeled label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private static func row(_ id: String, in app: XCUIApplication) -> XCUIElement {
        element("add-members-row-\(id)", in: app)
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Waits (bounded) for `element`'s label to become `label`.
    @MainActor
    private static func wait(_ element: XCUIElement, label: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(label)")
    }

    /// Waits (bounded) for `element`'s accessibility value to become `value`.
    @MainActor
    private static func wait(_ element: XCUIElement, value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never \(value)")
    }
}
