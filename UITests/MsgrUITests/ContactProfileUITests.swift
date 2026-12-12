import XCTest

/// MSGR-18.2-IOS: the contact profile on the DEBUG-only seeded launch — an in-memory keychain holding a registration,
/// the Conversation artboard's chat (`-msgr-ui-test-chats conversation`) and `-msgr-ui-test-contact-profile`, which
/// gives Mara a stored identity key (trusted on first use), her decrypted profile name and username (`known`; neither
/// with `unknown`) and the storage-backed fake relay (`UITestConversationMessaging`: Block, the timer and Mute write
/// what the live path stores). Nothing here reaches a server. Every wait is on the element's own state, bounded.
final class ContactProfileUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// AC1: the header name opens the contact profile (not Verify safety number) with the displayed name, the Profile
    /// name and Username rows, the three action buttons and the rows in the artboard's top-to-bottom order.
    @MainActor
    func testTheHeaderOpensTheContactProfile() {
        let app = Self.openProfile()

        XCTAssertFalse(Self.element("safety-number-title", in: app).exists, "the header still opens Verify")
        let name = Self.element("contact-profile-name", in: app)
        XCTAssertEqual(name.label, "Mara Okafor")
        let profileName = Self.element("contact-profile-profile-name", in: app)
        XCTAssertTrue(profileName.waitForExistence(timeout: UIWait.standard), "no Profile name row")
        XCTAssertEqual(profileName.label, "Profile name")
        XCTAssertEqual(profileName.value as? String, "Mara Okafor")
        let username = Self.element("contact-profile-username", in: app)
        XCTAssertTrue(username.exists, "no Username row")
        XCTAssertEqual(username.label, "Username")
        XCTAssertEqual(username.value as? String, "mara.42")

        let message = app.buttons["contact-profile-message"]
        let voice = app.buttons["contact-profile-voice"]
        let video = app.buttons["contact-profile-video"]
        XCTAssertTrue(message.exists && voice.exists && video.exists, "an action button is missing")
        XCTAssertEqual([message.label, voice.label, video.label], ["Message", "Voice", "Video"])
        XCTAssertTrue(voice.isEnabled && video.isEnabled, "calls are disabled in an accepted, trusted 1:1 chat")
        XCTAssertLessThan(message.frame.maxX, voice.frame.minX, "Message is not left of Voice")
        XCTAssertLessThan(voice.frame.maxX, video.frame.minX, "Voice is not left of Video")
        XCTAssertEqual(message.frame.width, video.frame.width, accuracy: 1, "the action buttons are not equal")

        let block = Self.element("contact-profile-block", in: app)
        Self.scrollIntoView(block, in: app)
        XCTAssertEqual(block.label, "Block Mara")
        let order = [
            name, message, profileName, username,
            Self.element("contact-profile-timer", in: app),
            Self.element("contact-profile-verify", in: app),
            Self.element("contact-profile-mute", in: app),
            block,
        ]
        var previousY = -CGFloat.greatestFiniteMagnitude
        for element in order {
            XCTAssertTrue(element.exists, "\(element.identifier) is missing")
            XCTAssertGreaterThan(element.frame.minY, previousY, "\(element.identifier) is out of the artboard's order")
            previousY = element.frame.minY
        }
        for element in order.dropFirst() + [voice, video, app.buttons["contact-profile-back"]] {
            XCTAssertGreaterThanOrEqual(element.frame.height, 44, element.identifier)
            XCTAssertFalse(element.label.isEmpty, "\(element.identifier) has no accessibility label")
        }
        XCTAssertEqual(Self.element("contact-profile-timer", in: app).value as? String, "1 week")
        XCTAssertEqual(Self.element("contact-profile-verify", in: app).value as? String, "Not verified")
        XCTAssertEqual(Self.element("contact-profile-mute", in: app).value as? String, "Off")
    }

    /// AC1's boundary: a peer whose profile name and username are unknown shows neither row.
    @MainActor
    func testUnknownProfileNameAndUsernameRowsAreHidden() {
        let app = Self.openProfile(fixture: "unknown")

        XCTAssertTrue(Self.element("contact-profile-verify", in: app).waitForExistence(timeout: UIWait.standard))
        XCTAssertFalse(Self.element("contact-profile-profile-name", in: app).exists, "an unknown profile name row")
        XCTAssertFalse(Self.element("contact-profile-username", in: app).exists, "an unknown username row")
    }

    /// AC2: Verify safety number → Mark as verified → back: the row reads Verified and the title shows the check.
    @MainActor
    func testVerifyingThroughTheProfileUpdatesTheRowAndTitle() {
        let app = Self.openProfile()
        let verify = Self.element("contact-profile-verify", in: app)
        XCTAssertEqual(verify.value as? String, "Not verified")
        XCTAssertFalse(Self.element("contact-profile-verified", in: app).exists, "an unverified contact has the check")

        verify.tap()
        XCTAssertTrue(
            Self.element("safety-number-title", in: app).waitForExistence(timeout: UIWait.standard),
            "Verify safety number never opened from the profile"
        )
        let toggle = app.switches["safety-number-mark-verified"]
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard), "no Mark as verified")
        XCTAssertEqual(toggle.value as? String, "0")
        Self.turnOn(toggle)
        let back = app.buttons["safety-number-back"]
        XCTAssertEqual(back.label, "Back to contact profile", "Verify's Back names the wrong destination")
        back.tap()

        Self.wait(for: verify, value: "Verified", "the Verify row never read Verified")
        XCTAssertTrue(
            Self.element("contact-profile-verified", in: app).waitForExistence(timeout: UIWait.standard),
            "the title shows no verified check"
        )
    }

    /// AC3: Mute notifications flips the stored flag and the row follows it; picking 1 week from Disappearing
    /// messages reads 1 week on return (the fixture's 1 week is turned Off first, so the pick is observable).
    @MainActor
    func testMuteAndTimerRowsFollowTheirStores() {
        let app = Self.openProfile()
        let mute = Self.element("contact-profile-mute", in: app)
        XCTAssertEqual(mute.value as? String, "Off")
        mute.tap()
        Self.wait(for: mute, value: "On", "Mute never read On")
        XCTAssertTrue(
            Self.element("contact-profile-mute-note", in: app).waitForExistence(timeout: UIWait.standard),
            "a muted contact's profile does not say notifications still arrive"
        )
        mute.tap()
        Self.wait(for: mute, value: "Off", "Mute never read Off again")

        let timer = Self.element("contact-profile-timer", in: app)
        XCTAssertEqual(timer.value as? String, "1 week")
        Self.pickTimer("timer-option-off", from: timer, in: app)
        Self.wait(for: timer, value: "Off", "the timer row never read Off")
        Self.pickTimer("timer-option-1-week", from: timer, in: app)
        Self.wait(for: timer, value: "1 week", "the timer row never read 1 week on return")
    }

    /// AC4: Block Mara asks first (Cancel changes nothing), and confirming blocks through the existing flow against
    /// the fake relay: the button then reads Unblock Mara.
    @MainActor
    func testBlockConfirmationBlocksAndRelabels() {
        let app = Self.openProfile()
        let block = Self.element("contact-profile-block", in: app)
        Self.scrollIntoView(block, in: app)
        XCTAssertEqual(block.label, "Block Mara")

        block.tap()
        XCTAssertTrue(app.staticTexts["Block Mara?"].waitForExistence(timeout: UIWait.standard), "no confirmation")
        app.cancelDialog()
        XCTAssertTrue(app.staticTexts["Block Mara?"].waitForNonExistence(timeout: UIWait.standard))
        XCTAssertEqual(block.label, "Block Mara", "Cancel blocked")

        block.tap()
        let confirm = app.buttons.matching(NSPredicate(
            format: "identifier == 'contact-profile-block-confirm' OR (label == 'Block Mara' AND identifier != %@)",
            "contact-profile-block"
        )).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard), "no Block in the confirmation")
        confirm.tap()

        let unblock = NSPredicate(format: "label == 'Unblock Mara'")
        let relabelled = XCTNSPredicateExpectation(predicate: unblock, object: block)
        XCTAssertEqual(XCTWaiter.wait(for: [relabelled], timeout: UIWait.standard), .completed, block.label)

        // A blocked chat's timer cannot change: the row is a disabled control, not a tappable-looking static text.
        let timer = Self.element("contact-profile-timer", in: app)
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: timer)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: UIWait.standard), .completed, "timer row enabled")
    }

    /// AC5's guard: a group's header still opens Group info, never the contact profile.
    @MainActor
    func testAGroupHeaderNeverOpensTheContactProfile() {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group"])
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the group's chat row never appeared")
        row.tap()
        let header = Self.element("conversation-group-info", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the group conversation never opened")
        header.tap()

        XCTAssertTrue(Self.element("group-name", in: app).waitForExistence(timeout: 10), "Group info never opened")
        XCTAssertFalse(Self.element("contact-profile", in: app).exists, "a group opened the contact profile")
    }

    // MARK: - Helpers

    @MainActor
    private static func openProfile(fixture: String = "known") -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-contact-profile", fixture,
        ])
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let header = element("conversation-contact-profile", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the conversation never opened")
        XCTAssertGreaterThanOrEqual(header.frame.height, 44)
        header.tap()
        XCTAssertTrue(
            element("contact-profile-name", in: app).waitForExistence(timeout: UIWait.standard),
            "the header did not open the contact profile"
        )
        return app
    }

    @MainActor
    private static func pickTimer(_ option: String, from row: XCUIElement, in app: XCUIApplication) {
        row.tap()
        let button = app.buttons[option]
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), "Disappearing messages never opened")
        button.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: UIWait.standard), .completed, option)
        let back = app.buttons["timer-back"]
        XCTAssertEqual(back.label, "Back to contact profile", "the Timer's Back names the wrong destination")
        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Back did not return to the profile")
    }

    /// Turns a SwiftUI toggle on by its switch (the trailing edge), then waits for the stored value to read back.
    @MainActor
    private static func turnOn(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        wait(for: toggle, value: "1", "Mark as verified stayed off")
    }

    @MainActor
    private static func wait(for element: XCUIElement, value: String, _ message: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, message)
    }

    @MainActor
    private static func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: UIWait.standard), "\(element.identifier) is missing")
        var swipes = 0
        while !element.isHittable, swipes < 3 {
            app.scrollViews.firstMatch.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(element.isHittable, "\(element.identifier) never scrolled on screen")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

@MainActor
extension ContactProfileUITests {
    static func launchChats(fixture: String) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-contact-profile", fixture,
        ])
    }

    /// Navigate by tapping the avatar, change the stored flag, then return through the same navigation stack.
    static func setVerification(_ verified: Bool, in app: XCUIApplication) {
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        row.coordinate(withNormalizedOffset: CGVector(dx: 44 / row.frame.width, dy: 0.5)).tap()
        let header = element("conversation-contact-profile", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard))
        header.tap()
        let verify = element("contact-profile-verify", in: app)
        scrollIntoView(verify, in: app)
        verify.tap()
        let toggle = app.switches["safety-number-mark-verified"]
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard))
        let control = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        wait(for: toggle, value: verified ? "1" : "0", "verification switch did not update")
        app.buttons["safety-number-back"].tap()
        wait(for: verify, value: verified ? "Verified" : "Not verified", "profile trust did not update")
        app.buttons["contact-profile-back"].tap()
        let back = app.buttons["conversation-back"]
        XCTAssertTrue(back.waitForExistence(timeout: UIWait.standard))
        back.tap()
        let predicate = NSPredicate(format: verified ? "exists == true AND label CONTAINS 'verified'" :
            "exists == true AND NOT (label CONTAINS 'verified')")
        let state = XCTNSPredicateExpectation(predicate: predicate, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: UIWait.standard), .completed, "chat avatar trust")
    }

    func testVerificationToggleUpdatesChatAvatarWithoutRelaunch() throws {
        let app = Self.launchChats(fixture: "known")
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        ChatListUITests.turnOffBlockScreenshots(in: app)
        for (index, verified) in [false, true, false].enumerated() {
            if index > 0 {
                Self.setVerification(verified, in: app)
            }
            let screenshot = row.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "Mara-avatar-\(index)-\(verified ? "verified" : "unverified")"
            attachment.lifetime = .keepAlways
            add(attachment)
            let bitmap = try XCTUnwrap(ChatListUITests.Bitmap(screenshot.image))
            let frame = row.frame
            let scale = CGFloat(bitmap.width) / frame.width / bitmap.scale
            // The seal's accent fill extends beyond the 48 pt avatar's trailing edge (x = 68).
            let y = (frame.height / 2 + 20) * scale
            let fill = try XCTUnwrap(bitmap.pixel(at: CGPoint(x: 70 * scale, y: y)))
            let background = try XCTUnwrap(bitmap.pixel(at: CGPoint(x: 75 * scale, y: y)))
            if verified {
                // MSGR-27.13-IOS: the accent is monochrome (no channel leads), so the seal reads by contrast alone.
                let channels = [fill.red, fill.green, fill.blue]
                let spread = (channels.max() ?? 0) - (channels.min() ?? 0)
                XCTAssertLessThanOrEqual(spread, 16, "seal fill is not monochrome: \(channels)")
                XCTAssertGreaterThan(abs(fill.blue - background.blue) + abs(fill.red - background.red), 60)
            } else {
                XCTAssertLessThan(abs(fill.blue - background.blue) + abs(fill.red - background.red), 8)
            }
        }
    }
}
