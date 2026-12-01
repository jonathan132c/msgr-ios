import XCTest

@MainActor
extension ChatListUITests {
    func testVerifiedAvatarSpokenOnceForPhotoAndInitials() {
        for (fixture, description) in [("known", "initials"), ("photo", "profile picture")] {
            let app = ContactProfileUITests.launchChats(fixture: fixture)
            let rows = app.buttons.matching(identifier: "chat-row-mara-okafor")
            let row = rows.firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
            Self.turnOffBlockScreenshots(in: app)
            XCTAssertEqual(rows.count, 1)
            XCTAssertFalse(row.label.contains("verified"))
            XCTAssertEqual(row.label.contains("profile picture"), fixture == "photo")
            let unverifiedPreview = row.value as? String
            keepAvatarScreenshot(row, name: "\(fixture)-unverified")
            ContactProfileUITests.setVerification(true, in: app)
            XCTAssertEqual(rows.count, 1)
            XCTAssertTrue(row.label.contains("\(description), safety number verified"), row.label)
            XCTAssertEqual(row.label.components(separatedBy: "verified").count, 2)
            XCTAssertEqual(row.value as? String, unverifiedPreview)
            keepAvatarScreenshot(row, name: "\(fixture)-verified")
            app.terminate()
        }
    }

    private func keepAvatarScreenshot(_ row: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: row.screenshot())
        attachment.name = "chat-mara-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
