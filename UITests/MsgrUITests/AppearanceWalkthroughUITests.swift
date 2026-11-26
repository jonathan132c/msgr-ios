import XCTest

/// MSGR-25.4-IOS AC3: in light mode, a driven walkthrough of every surface the criterion names — Settings, the chat
/// list, a conversation and the contact profile, plus New message, the attachment menu, the attachment preview, the
/// folder chip menu, Delete folder, the Nickname sheet, the Block confirmation and the in-app banner (and Privacy and
/// Disappearing messages on the way). Each is asserted light across its WHOLE surface — the window for a screen, the
/// sheet / card / dialog's own frame for an overlay — by the measured light-pixel share of the surface and of every
/// grid cell over it (`AppearanceScreen.assertLight`), and each judged screenshot is attached as the artifact
/// (exported by scripts/appearance-evidence.sh). Block screenshots is turned off first, through the real Privacy
/// switch (the banner's launch through its own `-msgr-ui-test-banner-screenshots-off`): sensitive screens capture
/// black otherwise. Every step waits, bounded, on its own element.
final class AppearanceWalkthroughUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.appearance = .dark }
        try await super.tearDown()
    }

    /// Settings, Privacy, the chat list, New message, a conversation, its attachment menu and preview, the contact
    /// profile, its Nickname sheet, its Block confirmation and the Disappearing messages screen.
    @MainActor
    func testLightModeWalkthroughShowsLightSurfaces() {
        let app = AppearanceScreen.launch(
            appearance: .light,
            extra: ["-msgr-ui-test-contact-profile", "known", "-msgr-ui-test-attachment-pick"]
        )
        XCTAssertTrue(AppearanceScreen.waitForScheme("light", in: app), "the app did not resolve light")

        // Settings + Privacy (Block screenshots off on the way).
        app.tabBars.buttons["tab-settings"].tap()
        XCTAssertTrue(app.buttons["settings-row-privacy"].waitForExistence(timeout: UIWait.standard), "no Settings")
        AppearanceScreen.assertLight("settings", in: app)
        app.buttons["settings-row-privacy"].tap()
        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard), "no Privacy")
        AppearanceScreen.assertLight("privacy", in: app)
        app.buttons["privacy-back"].tap()
        AppearanceScreen.turnOffBlockScreenshots(in: app)

        // The chat list and its New message sheet (the sheet's own frame: from its navigation bar down).
        AppearanceScreen.showChats(in: app)
        AppearanceScreen.assertLight("chat-list", in: app)
        app.buttons["chats-new-message"].tap()
        let username = element("new-message-username", in: app)
        XCTAssertTrue(username.waitForExistence(timeout: UIWait.standard), "New message never opened")
        AppearanceScreen.assertLight("new-message-sheet", surface: sheetSurface(in: app), in: app)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(username.waitForNonExistence(timeout: UIWait.standard), "New message did not close")

        // A conversation, its attachment menu and the attachment preview (Cancel sends nothing).
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "Mara's row never appeared")
        row.tap()
        let header = element("conversation-contact-profile", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard), "the conversation never opened")
        AppearanceScreen.assertLight("conversation", in: app)
        walkAttachments(in: app)

        // The contact profile, its Nickname sheet and its Block confirmation (both cancelled).
        header.tap()
        XCTAssertTrue(element("contact-profile-name", in: app).waitForExistence(timeout: UIWait.standard), "no profile")
        AppearanceScreen.assertLight("contact-profile", in: app)
        walkProfileSheets(in: app)

        // The Disappearing messages screen the profile pushes.
        let timer = element("contact-profile-timer", in: app)
        XCTAssertTrue(timer.waitForExistence(timeout: UIWait.standard), "no Disappearing messages row")
        timer.tap()
        XCTAssertTrue(app.buttons["timer-back"].waitForExistence(timeout: UIWait.standard), "no Timer screen")
        AppearanceScreen.assertLight("disappearing-messages", in: app)
    }

    /// The folder chip menu (a 0.6 s press on Work) and the Delete folder sheet it raises (cancelled), each measured
    /// over its own card / sheet: the scrim around them is the design's appearance-independent dimming.
    @MainActor
    func testLightModeFolderMenuAndDeleteFolderShowLight() {
        let app = AppearanceScreen.launch(appearance: .light, fixture: "folders")
        XCTAssertTrue(AppearanceScreen.waitForScheme("light", in: app), "the app did not resolve light")
        AppearanceScreen.turnOffBlockScreenshots(in: app)
        AppearanceScreen.showChats(in: app)
        let work = app.buttons["chip-folder-Work"]
        XCTAssertTrue(work.waitForExistence(timeout: UIWait.standard), "the folder chips never loaded")

        work.press(forDuration: 0.6)
        let menu = element("folder-menu", in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: UIWait.standard), "Work's menu never opened")
        AppearanceScreen.assertLight("folder-chip-menu", surface: menu.frame, in: app)

        app.buttons["folder-menu-delete"].tap()
        let sheet = element("delete-folder-sheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: UIWait.standard), "Delete folder never opened")
        AppearanceScreen.assertLight("delete-folder", surface: sheet.frame, in: app)
        app.buttons["delete-folder-cancel"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: UIWait.standard), "Cancel left Delete folder up")
    }

    /// The in-app banner, raised by a message through the opt-in encrypted relay (InAppBannerUITests' launch), measured
    /// over its card.
    @MainActor
    func testLightModeInAppBannerShowsLight() {
        let app = AppearanceScreen.launch(
            appearance: .light,
            extra: [
                "-msgr-ui-test-in-app-banner", "-msgr-ui-test-banner-clock", "-msgr-ui-test-banner-screenshots-off",
                "-msgr-ui-test-reduce-motion",
            ]
        )
        XCTAssertTrue(AppearanceScreen.waitForScheme("light", in: app), "the app did not resolve light")
        let state = element("banner-relay-state", in: app)
        XCTAssertTrue(wait(state, label: "ready"), "the banner relay never became ready (\(state.label))")
        app.buttons["banner-relay-mara"].tap()
        XCTAssertTrue(wait(state, label: "complete"), "the relay never delivered (\(state.label))")

        let card = app.buttons["in-app-banner-open"]
        XCTAssertTrue(card.waitForExistence(timeout: UIWait.standard), "no in-app banner")
        AppearanceScreen.assertLight("in-app-banner", surface: card.frame, in: app)
    }

    // MARK: - Steps

    /// Add attachment's menu (measured over its rows), then File — which the DEBUG `-msgr-ui-test-attachment-pick`
    /// launch answers with a fixture document — opening the real preview sheet, then Cancel.
    @MainActor
    private func walkAttachments(in app: XCUIApplication) {
        app.buttons["conversation-add-attachment"].tap()
        let file = app.buttons["File"]
        XCTAssertTrue(file.waitForExistence(timeout: UIWait.standard), "the attachment menu never opened")
        let rows = AppearanceScreen.union([app.buttons["Photo Library"], app.buttons["Camera"], file])
        AppearanceScreen.assertLight("attachment-menu", surface: rows, in: app)
        file.tap()

        // The preview's root identifier is inherited by its controls, so Cancel is found by its label within it.
        let cancel = app.buttons.matching(identifier: "attachment-preview").matching(
            NSPredicate(format: "label == 'Cancel'")
        ).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: UIWait.standard), "the attachment preview never opened")
        let previewSurface = presentedSheetSurface(below: cancel, in: app)
        AppearanceScreen.assertLight("attachment-preview", surface: previewSurface, in: app)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: UIWait.standard), "Cancel left the preview up")
    }

    /// The Nickname sheet (its own frame; Cancel saves nothing) and the Block confirmation dialog (cancelled).
    @MainActor
    private func walkProfileSheets(in app: XCUIApplication) {
        let nickname = element("contact-profile-nickname", in: app)
        XCTAssertTrue(nickname.waitForExistence(timeout: UIWait.standard), "no Nickname row")
        nickname.tap()
        let title = element("contact-profile-nickname-sheet-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: UIWait.standard), "the Nickname sheet never opened")
        AppearanceScreen.assertLight("nickname-sheet", surface: presentedSheetSurface(below: title, in: app), in: app)
        app.buttons["contact-profile-nickname-cancel"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: UIWait.standard), "Cancel left the Nickname sheet up")

        let block = element("contact-profile-block", in: app)
        scrollIntoView(block, in: app)
        block.tap()
        let question = app.staticTexts["Block Mara?"]
        XCTAssertTrue(question.waitForExistence(timeout: UIWait.standard), "no Block confirmation")
        let confirm = app.buttons.matching(NSPredicate(
            format: "identifier == 'contact-profile-block-confirm' OR (label == 'Block Mara' AND identifier != %@)",
            "contact-profile-block"
        )).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: UIWait.standard), "no Block in the confirmation")
        let dialog = app.sheets.firstMatch
        let dialogFrame = dialog.exists ? dialog.frame : AppearanceScreen.union([question, confirm])
        AppearanceScreen.assertLight("block-confirmation", surface: dialogFrame, in: app)
        app.cancelDialog()
        XCTAssertTrue(question.waitForNonExistence(timeout: UIWait.standard), "Cancel left the confirmation up")
        XCTAssertEqual(block.label, "Block Mara", "Cancel blocked")
    }

    // MARK: - Helpers

    /// A presented sheet's surface: from the top of its navigation bar to the bottom of the window.
    @MainActor
    private func sheetSurface(in app: XCUIApplication) -> CGRect {
        sheetSurface(from: app.navigationBars.firstMatch, in: app)
    }

    /// A system-presented sheet's surface: from its grabber (the sheet's top edge) — or, without one, from `content`'s
    /// upper edge — to the bottom of the window. Never a child element's own frame.
    @MainActor
    private func presentedSheetSurface(below content: XCUIElement, in app: XCUIApplication) -> CGRect {
        let grabber = app.buttons["Sheet Grabber"]
        return sheetSurface(from: grabber.exists ? grabber : content, in: app)
    }

    /// From `top`'s upper edge (less the sheet's own padding) to the bottom of the window, full width.
    @MainActor
    private func sheetSurface(from top: XCUIElement, in app: XCUIApplication) -> CGRect {
        let window = AppearanceScreen.screenSurface(in: app)
        let minY = top.exists ? max(top.frame.minY - 8, window.minY) : window.minY
        return CGRect(x: window.minX, y: minY, width: window.width, height: window.maxY - minY)
    }

    /// Swipes up (at most four times) until `target` is hittable above the tab bar.
    @MainActor
    private func scrollIntoView(_ target: XCUIElement, in app: XCUIApplication) {
        let bottom = app.windows.firstMatch.frame.maxY - 100
        for _ in 0 ..< 4 where !target.isHittable || target.frame.maxY > bottom {
            app.swipeUp()
        }
    }

    /// Waits, bounded, for `target`'s label to read `label`.
    @MainActor
    private func wait(_ target: XCUIElement, label: String) -> Bool {
        let signal = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: target)
        return XCTWaiter.wait(for: [signal], timeout: 15) == .completed
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
