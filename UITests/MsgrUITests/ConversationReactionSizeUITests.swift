import XCTest

/// MSGR-5.24-IOS: the long-press menu's quick-reaction emoji render at 1.5x the size they rendered at before, none
/// clipped or overlapping, every target at least 44 x 44 pt and no smaller than before (two palette rows of three),
/// and tapping one still attaches the reaction.
///
/// The emoji's rendered size is measured on the pixels the system palette draws (each `message-react-<emoji>`
/// element's screenshot: the box of every pixel that differs from the cell's background), never on a token, so a
/// palette that ignored the label's size keeps the glyph at `baselineGlyph` and fails here. `baselineGlyph` is that
/// same measurement taken on the tree before this change, on the gate's destination (iPhone 15, iOS 17.5, default
/// Dynamic Type) — a different device or text size draws a different glyph.
final class ConversationReactionSizeUITests: XCTestCase {
    private static let messageID = "mara-okafor-1402"
    private static let quickReactions = ["❤️", "👍", "👎", "😂", "😮", "😢"]
    /// Each quick-reaction emoji's measured ink box before MSGR-5.24-IOS, in points, by emoji: the pre-change
    /// palette (`Button(emoji)`) measured by `glyphSize` on iPhone 15 / iOS 17.5 at the default text size.
    private static let baselineGlyph: [String: CGSize] = [
        "❤️": CGSize(width: 15.68, height: 15.35),
        "👍": CGSize(width: 15.68, height: 15.68),
        "👎": CGSize(width: 15.35, height: 15.68),
        "😂": CGSize(width: 16.35, height: 15.01),
        "😮": CGSize(width: 15.01, height: 15.01),
        "😢": CGSize(width: 15.01, height: 15.01),
    ]
    /// How far one emoji's measured ratio may sit from 1.5. The palette rasterized its former text title itself, and
    /// the system draws one emoji glyph slightly differently as a menu title and as SwiftUI text (the label is exactly
    /// 1.5x its own base glyph: QuickReactionRenderTests), so single glyphs land within ±12 % of 1.5x (measured on
    /// iPhone 15 / iOS 17.5: 1.43 to 1.67) while an unchanged emoji reads 1.0 and fails.
    private static let glyphRatioTolerance: CGFloat = 0.18
    /// How far the six emoji's mean ratio may sit from 1.5 (measured: 1.52).
    private static let rowRatioTolerance: CGFloat = 0.05
    /// Pixels this close to a cell's edge, or inside a corner box of the menu's radius, are the menu's own chrome.
    private static let edgeMargin: CGFloat = 2
    private static let menuCornerRadius: CGFloat = 14
    /// The platform's minimum touch target.
    private static let minimumTarget: CGFloat = 44
    /// A quick-reaction cell before MSGR-5.24-IOS, measured on the same destination.
    private static let baselineCell = CGSize(width: 39, height: 54)

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testQuickReactionEmojiRenderAtOneAndAHalfTimesTheirPreviousSize() throws {
        let app = openConversation()
        defer { app.terminate() }
        openContextMenu(on: "message-body-\(Self.messageID)", in: app)
        attachScreenshot("quick-reactions-enlarged", in: app)
        var measured: [String] = []
        var ratios: [CGFloat] = []
        for emoji in Self.quickReactions {
            let glyph = try glyphSize(of: element("message-react-\(emoji)", in: app))
            let before = try XCTUnwrap(Self.baselineGlyph[emoji])
            let ratio = (width: glyph.width / before.width, height: glyph.height / before.height)
            measured.append("\(emoji) \(glyph.width)x\(glyph.height) ratio \(ratio.width)x\(ratio.height)")
            ratios += [ratio.width, ratio.height]
            XCTAssertEqual(ratio.width, 1.5, accuracy: Self.glyphRatioTolerance, "\(emoji) width ratio")
            XCTAssertEqual(ratio.height, 1.5, accuracy: Self.glyphRatioTolerance, "\(emoji) height ratio")
        }
        let mean = ratios.reduce(0, +) / CGFloat(ratios.count)
        XCTAssertEqual(mean, 1.5, accuracy: Self.rowRatioTolerance, "the row's mean ratio, before -> after")
        measured.append("mean ratio \(mean)")
        let record = XCTAttachment(string: measured.joined(separator: "\n"))
        record.name = "quick-reaction-glyph-sizes"
        record.lifetime = .keepAlways
        add(record)
    }

    @MainActor
    func testEnlargedQuickReactionsAreWholeApartAndKeepTheirTargets() {
        let app = openConversation()
        defer { app.terminate() }
        openContextMenu(on: "message-body-\(Self.messageID)", in: app)
        let window = app.windows.firstMatch.frame
        let frames = Self.quickReactions.map { element("message-react-\($0)", in: app).frame }
        for (emoji, frame) in zip(Self.quickReactions, frames) {
            XCTAssertTrue(window.contains(frame), "\(emoji) \(frame) is cut off by the window \(window)")
            XCTAssertTrue(element("message-react-\(emoji)", in: app).isHittable, "\(emoji) is not hittable")
            // The system palette splits the menu's width evenly between its cells; laid out as two rows of three,
            // every cell keeps the 44 x 44 pt minimum touch target in both dimensions and never shrinks.
            XCTAssertGreaterThanOrEqual(frame.width, Self.minimumTarget, "\(emoji) target width")
            XCTAssertGreaterThanOrEqual(frame.height, Self.minimumTarget, "\(emoji) target height")
            XCTAssertGreaterThanOrEqual(frame.width, Self.baselineCell.width, "\(emoji) target width shrank")
            XCTAssertGreaterThanOrEqual(frame.height, Self.baselineCell.height - 0.5, "\(emoji) target height shrank")
        }
        for first in frames.indices {
            for second in frames.indices where second > first {
                XCTAssertFalse(
                    frames[first].insetBy(dx: 0.5, dy: 0.5).intersects(frames[second]),
                    "\(Self.quickReactions[first]) \(frames[first]) overlaps \(Self.quickReactions[second])"
                )
            }
        }
        let row = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
        XCTAssertLessThanOrEqual(row.width, window.width, "the quick-reaction row is wider than the phone")
    }

    /// AC2: long-press, tap an enlarged emoji, and observe the reaction attached under the message. The scroll launch
    /// sends through local storage (`UITestConversationMessaging`), so the pill is what the store now holds.
    @MainActor
    func testTappingAnEnlargedQuickReactionAttachesIt() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-scroll",
        ])
        defer { app.terminate() }
        waitFor("chat-row-mara-okafor", in: app, hittable: true).tap()
        let messageID = "scroll-history-83"
        openContextMenu(on: "message-body-\(messageID)", in: app)

        waitFor("message-react-❤️", in: app, hittable: true).tap()

        let pill = element("message-reaction-\(messageID)-❤️", in: app)
        let attached = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", "❤️, 1 reaction, including yours"),
            object: pill
        )
        assertCompleted([attached], in: app, context: "the tapped ❤️ is attached to the long-pressed message")
        attachScreenshot("quick-reaction-attached", in: app)
    }

    // MARK: Helpers

    @MainActor
    private func openConversation() -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
        ])
        waitFor("chat-row-mara-okafor", in: app, hittable: true).tap()
        waitFor("message-body-\(Self.messageID)", in: app, hittable: true)
        return app
    }

    /// Long-presses `identifier` until the menu shows (a press the list swallows is retried, at most three times),
    /// then waits for all six quick reactions.
    @MainActor
    private func openContextMenu(on identifier: String, in app: XCUIApplication) {
        let menu = element("message-menu-more", in: app)
        for _ in 0 ..< 3 where !menu.exists {
            waitFor(identifier, in: app, hittable: true).press(forDuration: 1)
            _ = menu.waitForExistence(timeout: UIWait.probe)
        }
        waitFor("message-menu-more", in: app, hittable: true)
        for emoji in Self.quickReactions {
            waitFor("message-react-\(emoji)", in: app, hittable: true)
        }
    }

    /// The box, in points, of every pixel of `cell`'s screenshot that differs from the cell's background (its
    /// top-leading pixel): the emoji the palette drew, whatever the cell's own size.
    @MainActor
    private func glyphSize(of cell: XCUIElement) throws -> CGSize {
        let screenshot = cell.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage, "no pixels for \(cell.identifier)")
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        let scale = CGFloat(width) / max(cell.frame.width, 1)
        let margin = Int(Self.edgeMargin * scale)
        let corner = Int(Self.menuCornerRadius * scale)
        let backgroundOffset = (margin * width + width / 2) * 4
        let background = Array(pixels[backgroundOffset ..< backgroundOffset + 3])
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in margin ..< height - margin {
            for x in margin ..< width - margin {
                // The edge cells hold the menu's rounded corners and the row's separator: not the emoji.
                let cornerColumn = x < corner || x >= width - corner
                let cornerRow = y < corner || y >= height - corner
                let offset = (y * width + x) * 4
                let differs = (0 ..< 3).contains { abs(Int(pixels[offset + $0]) - Int(background[$0])) > 24 }
                guard differs, !(cornerColumn && cornerRow) else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, minX, "\(cell.identifier) drew no emoji")
        return CGSize(width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }

    @discardableResult
    @MainActor
    private func waitFor(_ identifier: String, in app: XCUIApplication, hittable: Bool = false) -> XCUIElement {
        let target = element(identifier, in: app)
        let present = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: hittable ? "exists == true AND hittable == true" : "exists == true"),
            object: target
        )
        assertCompleted([present], in: app, context: "\(identifier) is \(hittable ? "hittable" : "present")")
        return target
    }

    @MainActor
    private func assertCompleted(_ expectations: [XCTestExpectation], in app: XCUIApplication, context: String) {
        let result = XCTWaiter.wait(for: expectations, timeout: UIWait.standard)
        if result != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "\(context)-accessibility-tree"
            tree.lifetime = .keepAlways
            add(tree)
            attachScreenshot("\(context)-failure", in: app)
        }
        XCTAssertEqual(result, .completed, context)
    }

    @MainActor
    private func attachScreenshot(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "reaction-size-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
