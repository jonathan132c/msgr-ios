import UIKit
import XCTest

/// MSGR-4.5-IOS: the Chats tab against the Main artboard (design/msgr/Main.dc.html), on the DEBUG-only seeded launch:
/// an in-memory keychain holding a registration (`-msgr-ui-test-keychain registered`) and a throwaway encrypted
/// database seeded with the artboard's conversations (`-msgr-ui-test-chats artboard`). Nothing here reaches a server
/// or the simulator's real database.
final class ChatListUITests: XCTestCase {
    private static let artboardLabels = [
        "Mara Okafor, 14:06, 2 unread",
        "Note to Self, Pinned",
        "Tenants Union, 13:40",
        "Dad, 11:15",
        "Family, Yesterday",
        "Jonas Reyes, Yesterday",
        "Priya Lal, Mon",
    ]

    private static let artboardPreviews = [
        "Call me when you're free",
        "Boarding pass.pdf",
        "Ines: @you can you bring the sign-in sheet?",
        "Voice message · 0:42",
        "Sofia sent 6 photos",
        "Missed voice call",
        "Draft: I can cover Thursday if",
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - AC1

    @MainActor
    func testTheSevenSeededRowsAppearInArtboardOrderWithOnlyMarasBadge() {
        let app = Self.launch(fixture: "artboard")

        let rows = Self.rows(in: app)
        XCTAssertEqual(rows.map(\.label), Self.artboardLabels)
        XCTAssertEqual(rows.map { $0.value as? String }, Self.artboardPreviews)
        XCTAssertEqual(rows.filter { $0.label.contains("unread") }.map(\.label), ["Mara Okafor, 14:06, 2 unread"])
        for row in rows {
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, row.identifier)
        }
    }

    // MARK: - AC2

    @MainActor
    func testUnreadLeavesOnlyMaraAndAllBringsAllSevenBack() {
        let app = Self.launch(fixture: "artboard")
        XCTAssertEqual(Self.rows(in: app).count, 7)

        app.buttons["chip-unread"].tap()
        XCTAssertTrue(Self.waitForRowCount(1, in: app), "Unread did not narrow the list to one row")
        XCTAssertEqual(Self.rows(in: app).map(\.identifier), ["chat-row-mara-okafor"])
        XCTAssertTrue(app.buttons["chip-unread"].isSelected)

        app.buttons["chip-all"].tap()
        XCTAssertTrue(Self.waitForRowCount(7, in: app), "All did not bring the seven rows back")
        XCTAssertEqual(Self.rows(in: app).map(\.label), Self.artboardLabels)
    }

    // MARK: - AC3

    @MainActor
    func testSearchingTenantListsOnlyTenantsUnion() {
        let app = Self.launch(fixture: "artboard")
        let search = app.textFields["chats-search"]
        XCTAssertTrue(search.exists)

        search.tap()
        search.typeText("tenant")

        XCTAssertTrue(Self.waitForRowCount(1, in: app), "the search did not narrow the list")
        XCTAssertEqual(Self.rows(in: app).map(\.identifier), ["chat-row-tenants-union"])
        XCTAssertFalse(app.buttons["chats-message-request"].exists, "the request row hides while searching")
    }

    // MARK: - AC5

    @MainActor
    func testAPendingRequestRendersAboveTheRowsWithTheExactCopy() {
        let app = Self.launch(fixture: "artboard")

        let request = app.buttons["chats-message-request"]
        XCTAssertTrue(request.exists, "the request row is missing")
        XCTAssertEqual(request.label, "1 message request, Accept, block or report before they see anything")
        let firstRow = Self.rows(in: app)[0]
        XCTAssertLessThanOrEqual(request.frame.maxY, firstRow.frame.minY, "the request row is not above the rows")
        XCTAssertGreaterThanOrEqual(request.frame.height, 44)
    }

    @MainActor
    func testNoRequestRowWithoutAPendingRequest() {
        let app = Self.launch(fixture: "artboard-no-request")

        XCTAssertEqual(Self.rows(in: app).count, 7)
        XCTAssertFalse(app.buttons["chats-message-request"].exists)
    }

    // MARK: - AC6

    @MainActor
    func testTokensOnScreenTitleSearchSelectedChipAndFab() throws {
        // MSGR-25.4-IOS: the app follows the device's appearance, and these are the DARK palette's values.
        XCUIDevice.shared.appearance = .dark
        let app = Self.launch(fixture: "artboard")
        XCTAssertTrue(app.staticTexts["title-chats"].exists)

        let fab = app.buttons["chats-new-message"]
        XCTAssertTrue(fab.exists)
        XCTAssertEqual(fab.frame.width, 56, accuracy: 0.5)
        XCTAssertEqual(fab.frame.height, 56, accuracy: 0.5)
        XCTAssertEqual(fab.label, "New message")

        let search = app.textFields["chats-search"].frame
        // Between the magnifier and the text: the field's background, no glyph.
        let searchProbe = CGPoint(x: search.minX - 4, y: search.midY)

        // The chat list is a sensitive screen (MSGR-11.13-IOS) and Block screenshots defaults on, so a screenshot shows
        // black there; the tokens are only observable once the user turns it off in Privacy.
        let blocked = try XCTUnwrap(Bitmap(XCUIScreen.main.screenshot().image), "screenshot not decodable")
        Self.assertPixel(in: blocked, at: searchProbe, is: 0x000000, "search while Block screenshots is on")
        Self.turnOffBlockScreenshots(in: app)
        XCTAssertTrue(
            Self.waitForPixel(at: searchProbe, notToBe: 0x000000),
            "the chat list stayed black after Block screenshots was turned off"
        )

        let screenshot = try XCTUnwrap(Bitmap(XCUIScreen.main.screenshot().image), "screenshot not decodable")
        Self.assertPixel(in: screenshot, at: searchProbe, is: 0x1F262A, "search background")

        let chipAll = app.buttons["chip-all"]
        XCTAssertTrue(chipAll.isSelected)
        // MSGR-27.7-IOS / MSGR-27.13-IOS: the selected chip and the New message button are the monochrome accent fade —
        // accent1 (#FFFFFF) toward the leading edge, accent2 (#CDD3CF) toward the trailing one — with near-black
        // onAccent (#0F1315) text.
        // 6 pt inside each side on the middle line, so a flat fill would read the same at both points. The monochrome
        // pair's red step is 0xFF → 0xCD = 50, and on the 56 pt square FAB the 135° fade spans only (44 / 56) / 2
        // ≈ 39 % between the two probes — about 20 — so the floor is half that; a flat fill reads ~0.
        for (what, frame) in [("selected chip", chipAll.frame), ("New message button", fab.frame)] {
            let leading = try XCTUnwrap(screenshot.pixel(at: CGPoint(x: frame.minX + 6, y: frame.midY)), what)
            let trailing = try XCTUnwrap(screenshot.pixel(at: CGPoint(x: frame.maxX - 6, y: frame.midY)), what)
            Self.assertColor(leading, is: 0xFFFFFF, tolerance: 48, "\(what) leading tone")
            Self.assertColor(trailing, is: 0xCDD3CF, tolerance: 48, "\(what) trailing tone")
            XCTAssertGreaterThan(leading.red - trailing.red, 10, "\(what) is flat, not the fade")
        }
        let darkest = try XCTUnwrap(screenshot.darkestPixel(in: chipAll.frame.insetBy(dx: 12, dy: 12)))
        Self.assertColor(darkest, is: 0x0F1315, tolerance: 16, "selected chip text")
    }

    // MARK: - Tap targets and Settings

    @MainActor
    func testEveryChipAndHeaderButtonIsAtLeast44Points() {
        let app = Self.launch(fixture: "artboard")

        for identifier in [
            "chip-all", "chip-folder-Work", "chip-folder-Family", "chip-unread", "chip-edit-folders",
            "chats-camera", "chats-more-options", "chats-new-message",
        ] {
            let element = app.buttons[identifier]
            XCTAssertTrue(element.exists, identifier)
            XCTAssertGreaterThanOrEqual(element.frame.height, 44, identifier)
            XCTAssertGreaterThanOrEqual(element.frame.width, 44, identifier)
        }
        XCTAssertEqual(app.buttons["chats-camera"].label, "Camera")
        XCTAssertEqual(app.buttons["chats-more-options"].label, "More options")
        // MSGR-4.18-IOS: Edit folders replaced the chip row's New folder button.
        XCTAssertEqual(app.buttons["chip-edit-folders"].label, "Edit folders")
        XCTAssertFalse(app.buttons["chip-new-folder"].exists, "the chip row still has New folder")
    }

    @MainActor
    func testSettingsPrivacyRowLeadsToPrivacy() {
        let app = Self.launch(fixture: "empty")
        app.tabBars.buttons["tab-settings"].tap()

        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        XCTAssertGreaterThanOrEqual(privacy.frame.height, 44)
        privacy.tap()

        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Privacy never opened"
        )
    }

    @MainActor
    func testAFreshDatabaseShowsNoteToSelfPinned() {
        let app = Self.launch(fixture: "empty")

        XCTAssertEqual(Self.rows(in: app).map(\.label), ["Note to Self, Pinned"])
    }

    // MARK: - Helpers

    @MainActor
    private static func launch(fixture: String) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture])
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: 10), "Chats never appeared")
        let firstRow = app.buttons.matching(rowPredicate).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10), "no conversation row appeared")
        return app
    }

    /// Computed, not stored: NSPredicate is not Sendable, so a stored static fails Swift 6 strict concurrency.
    private static var rowPredicate: NSPredicate {
        NSPredicate(format: "identifier BEGINSWITH 'chat-row-'")
    }

    /// The conversation rows, top to bottom.
    @MainActor
    private static func rows(in app: XCUIApplication) -> [XCUIElement] {
        app.buttons.matching(rowPredicate).allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// Waits on the row query itself (XCUITest re-evaluates it), bounded by `UIWait.standard`.
    @MainActor
    private static func waitForRowCount(_ count: Int, in app: XCUIApplication) -> Bool {
        let predicate = NSPredicate { object, _ in
            (object as? XCUIElementQuery)?.count == count
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.buttons.matching(rowPredicate))
        return XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
    }

    struct RGB {
        let red: Int
        let green: Int
        let blue: Int
    }

    /// A screenshot decoded ONCE into sRGB RGBA bytes, addressed in points.
    struct Bitmap {
        let width: Int
        let height: Int
        let scale: CGFloat
        let bytes: [UInt8]

        init?(_ image: UIImage) {
            guard let cgImage = image.cgImage,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            width = cgImage.width
            height = cgImage.height
            scale = image.scale
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(
                    data: raw.baseAddress,
                    width: cgImage.width,
                    height: cgImage.height,
                    bitsPerComponent: 8,
                    bytesPerRow: cgImage.width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
                return true
            }
            guard drawn else { return nil }
            bytes = buffer
        }

        /// The pixel under `point` (in points; row 0 is the top of the screen).
        func pixel(at point: CGPoint) -> RGB? {
            let x = Int(point.x * scale)
            let y = Int(point.y * scale)
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let offset = (y * width + x) * 4
            return RGB(red: Int(bytes[offset]), green: Int(bytes[offset + 1]), blue: Int(bytes[offset + 2]))
        }

        /// The darkest pixel (lowest channel sum) inside `rect`.
        func darkestPixel(in rect: CGRect) -> RGB? {
            var darkest: RGB?
            let sum = { (rgb: RGB) in rgb.red + rgb.green + rgb.blue }
            for y in stride(from: rect.minY, to: rect.maxY, by: 1 / scale) {
                for x in stride(from: rect.minX, to: rect.maxX, by: 1 / scale) {
                    if let rgb = pixel(at: CGPoint(x: x, y: y)), darkest.map({ sum(rgb) < sum($0) }) ?? true {
                        darkest = rgb
                    }
                }
            }
            return darkest
        }
    }

    private static func assertPixel(
        in image: Bitmap,
        at point: CGPoint,
        is hex: UInt32,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let rgb = image.pixel(at: point) else {
            XCTFail("\(what): no pixel at \(point)", file: file, line: line)
            return
        }
        assertColor(rgb, is: hex, tolerance: 4, what, file: file, line: line)
    }

    private static func assertColor(
        _ rgb: RGB,
        is hex: UInt32,
        tolerance: Int,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expected = [Int((hex >> 16) & 0xFF), Int((hex >> 8) & 0xFF), Int(hex & 0xFF)]
        let actual = [rgb.red, rgb.green, rgb.blue]
        for (want, got) in zip(expected, actual) where abs(want - got) > tolerance {
            XCTFail(
                "\(what): got \(actual), want \(expected) within \(tolerance)",
                file: file,
                line: line
            )
            return
        }
    }
}

/// Block screenshots (MSGR-11.13-IOS): the chat list is a sensitive screen, so the token test turns the preference off
/// before it samples pixels.
@MainActor
extension ChatListUITests {
    /// Settings > Privacy > Block screenshots off (the row is one button; its accessibility value is "1"/"0"), then
    /// Back and the Chats tab. Each step waits on its own element, bounded by `UIWait.standard`.
    static func turnOffBlockScreenshots(in app: XCUIApplication) {
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(
            app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard),
            "Privacy never opened"
        )

        let toggle = app.descendants(matching: .any).matching(identifier: "privacy-row-block-screenshots").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard), "Block screenshots row never appeared")
        // Clear of the home-indicator strip too: on a 6.1" phone (iPhone 15) the row sits at the bottom edge once the
        // Stories and In-app sounds rows are above it, where it is "hittable" but a tap never reaches the switch.
        let bottom = app.windows.firstMatch.frame.maxY - 80
        for _ in 0 ..< 3 where !toggle.isHittable || toggle.frame.maxY > bottom {
            app.swipeUp()
        }
        XCTAssertEqual(toggle.value as? String, "1", "Block screenshots is not on by default")
        toggle.tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)
        XCTAssertEqual(
            XCTWaiter.wait(for: [off], timeout: UIWait.standard),
            .completed,
            "Block screenshots did not turn off"
        )

        // Privacy hides the tab bar: pop to Settings first.
        app.buttons["privacy-back"].tap()
        let chatsTab = app.tabBars.buttons["tab-chats"]
        XCTAssertTrue(chatsTab.waitForExistence(timeout: UIWait.standard), "Back did not pop Privacy")
        chatsTab.tap()
        XCTAssertTrue(
            app.textFields["chats-search"].waitForExistence(timeout: UIWait.standard),
            "Chats did not come back"
        )
    }

    /// Re-screenshots until the pixel under `point` is no longer `hex` (the secure container lifting), bounded by
    /// `UIWait.standard`.
    static func waitForPixel(at point: CGPoint, notToBe hex: UInt32) -> Bool {
        let target = (Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
        let predicate = NSPredicate { _, _ in
            guard let rgb = Bitmap(XCUIScreen.main.screenshot().image)?.pixel(at: point) else { return false }
            return (rgb.red, rgb.green, rgb.blue) != target
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
    }
}

/// MSGR-2.7-IOS AC4: the verified badge. Kept in an extension so the class body stays under SwiftLint's
/// type_body_length; XCTest discovers test methods declared in extensions too.
@MainActor
extension ChatListUITests {
    /// No artboard contact is verified, so no row draws the accent check or reads "verified".
    func testNoUnverifiedRowShowsTheVerifiedBadge() {
        let app = Self.launch(fixture: "artboard")

        XCTAssertFalse(Self.rows(in: app).contains { $0.label.contains("verified") })
        let badges = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'chat-row-verified-'"))
        XCTAssertEqual(badges.count, 0)
    }
}
