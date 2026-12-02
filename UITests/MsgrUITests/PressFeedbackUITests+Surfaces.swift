import UIKit
import XCTest

@MainActor
extension PressFeedbackUITests {
    func testCreateFolderPaintUsesTheDashedOutlineBoundsAndRadius() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "folders", "-msgr-ui-test-press-probe",
        ])
        let edit = app.buttons["chip-edit-folders"]
        XCTAssertTrue(edit.waitForExistence(timeout: UIWait.standard))
        let editFrame = edit.frame
        holdAndDragOff(from: edit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        let editTrace = try waitForRelease("chip-edit-folders", in: app)
        let circle = try XCTUnwrap(editTrace.last { $0.paint.pressed && $0.paint.isExpanded }?.paint)
        XCTAssertEqual(circle.nominal.size, CGSize(width: 36, height: 36))
        XCTAssertEqual(circle.radius, 19)
        XCTAssertEqual(circle.opacity, 1)
        XCTAssertEqual(editTrace.last?.paint.opacity, 0)
        XCTAssertEqual(edit.frame, editFrame)
        XCTAssertGreaterThanOrEqual(editFrame.height, 44)
        edit.tap()
        let create = app.buttons["folders-create"]
        XCTAssertTrue(create.waitForExistence(timeout: UIWait.standard))
        let frame = create.frame
        holdAndDragOff(
            from: create.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            offset: CGVector(dx: 0, dy: -180)
        )
        let trace = try waitForRelease("folders-create", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded }?.paint)
        let restored = try XCTUnwrap(trace.last?.paint)
        XCTAssertEqual(restored.nominal.width, app.frame.width - 40, accuracy: 0.5, "20 pt screen inset on each side")
        XCTAssertEqual(restored.nominal.height, 52, accuracy: 0.5)
        XCTAssertEqual(restored.radius, 18)
        XCTAssertEqual(restored.opacity, 0)
        XCTAssertEqual(held.radius, 19)
        XCTAssertEqual(held.opacity, 1)
        XCTAssertEqual(create.frame, frame)
    }

    func testNativeTabsAndFolderChipsPaintThroughTheSharedStyle() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "folders",
            "-msgr-ui-test-press-probe",
            "-msgr-ui-test-tab-hit-geometry",
        ])
        let chip = app.buttons["chip-unread"]
        XCTAssertTrue(chip.waitForExistence(timeout: UIWait.standard))
        chip.press(forDuration: 0.8)
        let chipTrace = try waitForRelease("chip-unread", in: app)
        let chipHeld = try XCTUnwrap(chipTrace.last { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertEqual(chipHeld.paint.nominal.height, 36)
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44)

        let calls = app.tabBars.buttons["tab-calls"]
        XCTAssertTrue(calls.waitForExistence(timeout: UIWait.standard))
        calls.press(forDuration: 0.8)
        let tabTrace = try waitForRelease("tab-calls", in: app)
        let settled = try XCTUnwrap(tabTrace.firstIndex { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertTrue(tabTrace[..<settled].contains {
            let growth = $0.paint.nominal.minX - $0.paint.painted.minX
            return $0.paint.pressed && growth > 0 && growth < 1
        }, "the first tab touch must render an intermediate spring frame")
        XCTAssertTrue(app.staticTexts["title-calls"].waitForExistence(timeout: UIWait.standard))
    }

    func testMentionSuggestionAcceptsAHoldInItsPadding() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group",
        ])
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        row.tap()
        let field = app.descendants(matching: .any)["conversation-composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: UIWait.standard))
        field.tap()
        field.typeText("@")
        let suggestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'conversation-mention-'"))
            .firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: UIWait.standard))
        let mention = suggestion.label
        suggestion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 2)).press(forDuration: 0.4)
        waitForValue(mention + " ", of: field, signal: "holding the suggestion padding completes the mention")
    }

    func testGroupInviteShareTriggerUsesTheSharedStyle() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group", "-msgr-ui-test-press-probe",
        ])
        let row = app.buttons["chat-row-tenants-union-group"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        row.tap()
        let header = app.descendants(matching: .any)["conversation-group-info"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard))
        header.tap()
        let invite = app.buttons["group-invite-link"]
        XCTAssertTrue(invite.waitForExistence(timeout: UIWait.standard))
        invite.tap()
        let share = app.buttons["invite-link-share"]
        XCTAssertTrue(share.waitForExistence(timeout: UIWait.standard))
        let request = app.staticTexts["press-invite-share-request"]
        waitForValue("None", of: request, signal: "share request before the press")
        holdAndDragOff(
            from: share.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
            offset: CGVector(dx: 0, dy: -180)
        )
        let trace = try waitForRelease("invite-link-share", in: app)
        XCTAssertTrue(trace.contains { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertEqual(request.value as? String, "None", "Dragging away should cancel the share request")
        share.tap()
        waitForValue(
            "https://msgr.example/g/0123456789abcdef0123456789abcdef",
            of: request,
            signal: "group invite URL requested by Share"
        )
    }

    func testAttachmentActionsKeepTheirOriginalLabelHitTargets() {
        let app = Self.conversationApp(extra: ["-msgr-ui-test-attachment-pick"])
        app.buttons["conversation-add-attachment"].tap()
        let file = app.buttons["File"]
        XCTAssertTrue(file.waitForExistence(timeout: UIWait.standard))
        file.tap()

        let preview = app.buttons.matching(identifier: "attachment-preview")
        let cancel = preview.matching(NSPredicate(format: "label == 'Cancel'")).firstMatch
        let send = preview.matching(NSPredicate(format: "label == 'Send'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: UIWait.standard))
        XCTAssertTrue(send.exists)
        let blankCell = send.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -24, dy: 0))
        blankCell.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: cancel)
        dismissed.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 1), .completed, "blank Cancel cell stayed inert")
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 44, dy: 0)).tap()
        let sent = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: send)
        sent.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [sent], timeout: 1), .completed, "blank Send cell stayed inert")

        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: UIWait.standard), "Cancel label dismisses the preview")
    }

    func testScannerCancelPaintsTheBarAndKeepsItsLabelTarget() throws {
        let app = Self.conversationApp()
        app.descendants(matching: .any)["conversation-contact-profile"].firstMatch.tap()
        let verify = app.buttons["contact-profile-verify"]
        XCTAssertTrue(verify.waitForExistence(timeout: UIWait.standard))
        verify.tap()
        let scan = app.buttons["safety-number-scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: UIWait.standard))
        scan.tap()

        let cancel = app.buttons["safety-number-scan-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: UIWait.standard))
        let center = cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.withOffset(CGVector(dx: -100, dy: 0)).tap()
        holdAndDragOff(from: center, offset: CGVector(dx: 0, dy: -180))
        let trace = try waitForRelease("safety-number-scan-cancel", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertGreaterThan(held.paint.nominal.width, 200, "paint spans the original full-width bar")
        XCTAssertGreaterThanOrEqual(held.paint.nominal.height, 44)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: UIWait.standard), "Cancel label dismisses the scanner")
        XCTAssertTrue(scan.exists)
    }
}
