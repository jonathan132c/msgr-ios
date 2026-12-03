import UIKit
import XCTest

/// MSGR-27.4-IOS: tappable rows and cards press through the shared MSGR-27.1-IOS style. Each test holds one finger on a
/// production row (`SynthesizedTouch`, so the screen can be read while it is down), reads the neighbours' frames
/// mid-hold, then drags off so nothing opens, and reads the DEBUG press probe's samples of the fill actually painted
/// (`-msgr-ui-test-press-probe`). The chat list uses the group launch with its 1:1 chats: the artboard seeds folders,
/// which give every row a context menu that takes over a long hold.
@MainActor
final class PressRowFeedbackUITests: XCTestCase, PressTraceReading {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: AC1

    func testChatListRowGrowsOnePointWithoutMovingItsNeighbours() throws {
        let app = Self.chatsApp()
        let rows = try Self.rows(app.buttons, prefix: "chat-row-", in: app)
        try assertHeldRow(rows[1], siblings: [rows[0], rows[2]], restFill: .none, in: app)
    }

    func testSettingsRowGrowsFromItsRestFillWithoutMovingItsNeighbours() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "artboard", "-msgr-ui-test-press-probe",
        ])
        let settings = app.tabBars.buttons["tab-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: UIWait.standard))
        settings.tap()
        let row = app.buttons["settings-row-notifications"]
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard))
        try assertHeldRow(
            row,
            siblings: [app.buttons["settings-row-profile"], app.buttons["settings-row-privacy"]],
            restFill: .kept,
            in: app
        )
    }

    func testCallShortcutCardGrowsFromItsRestFillWithoutMovingItsNeighbours() throws {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-contact-profile", "known", "-msgr-ui-test-press-probe",
        ])
        let chat = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(chat.waitForExistence(timeout: UIWait.standard))
        chat.tap()
        let header = app.descendants(matching: .any)["conversation-contact-profile"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: UIWait.standard))
        header.tap()
        let voice = app.buttons["contact-profile-voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: UIWait.standard))
        let neighbours = [
            app.buttons["contact-profile-message"],
            app.buttons["contact-profile-video"],
            app.descendants(matching: .any)["contact-profile-name"].firstMatch,
            app.descendants(matching: .any)["contact-profile-profile-name"].firstMatch,
        ]
        try assertHeldRow(voice, siblings: neighbours, restFill: .kept, in: app)
        XCTAssertTrue(voice.exists, "dragging off the card must not start a call")
    }

    // MARK: AC2

    func testReduceMotionPaintsTheGrownChatRowOnTheFirstPressedFrame() throws {
        let app = Self.chatsApp(extra: ["-msgr-ui-test-reduce-motion"])
        let rows = try Self.rows(app.buttons, prefix: "chat-row-", in: app)
        let trace = try assertHeldRow(rows[1], siblings: [rows[0], rows[2]], restFill: .none, in: app)
        let rest = try XCTUnwrap(trace.first { !$0.paint.pressed }).paint
        let firstHeld = try XCTUnwrap(trace.first { $0.paint.pressed }).paint
        XCTAssertTrue(firstHeld.isExpanded, "the first pressed frame is already grown")
        for sample in trace.map(\.paint) {
            // No intermediate frame: every evaluated paint is either the rest shape or the fully grown one.
            XCTAssertEqual(sample.isExpanded, sample.pressed)
            XCTAssertEqual(sample.painted, sample.pressed ? rest.nominal.insetBy(dx: -1, dy: -1) : rest.nominal)
            XCTAssertEqual(sample.radius, rest.radius + (sample.pressed ? 1 : 0), accuracy: 0.001)
            XCTAssertEqual(sample.opacity, sample.pressed ? 1 : 0)
        }
    }
}

// MARK: - Helpers

extension PressRowFeedbackUITests {
    /// Whether the row draws a fill at rest (kept unchanged while not held) or only the raised fill while held.
    enum RestFill {
        case none
        case kept
    }

    /// When the neighbours are read: well after touch-down, and before the finger leaves at `holdDuration`.
    static let readAfter: TimeInterval = 0.8
    static let holdDuration: TimeInterval = 2.5

    /// The group fixture plus its 1:1 chats: several rows and no folders, so no row carries a context menu.
    static func chatsApp(extra: [String] = []) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "group",
            "-msgr-ui-test-add-members", "members", "-msgr-ui-test-press-probe",
        ] + extra)
    }

    /// The first three on-screen elements of `query` whose identifier starts with `prefix`, top to bottom.
    static func rows(_ query: XCUIElementQuery, prefix: String, in app: XCUIApplication) throws -> [XCUIElement] {
        let matching = query.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        XCTAssertTrue(matching.firstMatch.waitForExistence(timeout: UIWait.standard), "no \(prefix) rows")
        // Each XCUIElement property read re-resolves the element against the running app, so every frame is
        // snapshotted once and the filter and sort compare only the stored CGRects.
        let appFrame = app.frame
        let rows = matching.allElementsBoundByIndex
            .map { (element: $0, frame: $0.frame) }
            .filter { !$0.frame.isEmpty && appFrame.contains($0.frame) }
            .sorted { $0.frame.minY < $1.frame.minY }
            .map(\.element)
        XCTAssertGreaterThanOrEqual(rows.count, 3, "three \(prefix) rows on screen")
        return Array(rows.prefix(3))
    }

    /// Holds `row`, measures its neighbours mid-hold against their resting frames, drags off, and checks the traced
    /// paint grew exactly 1 pt beyond the row on every side and was restored on release. Returns the trace.
    @discardableResult
    func assertHeldRow(
        _ row: XCUIElement,
        traceID: String? = nil,
        siblings: [XCUIElement],
        restFill: RestFill,
        checksSize: Bool = true,
        liftInPlace: Bool = false,
        in app: XCUIApplication
    ) throws -> [PressFeedbackUITests.Sample] {
        XCTAssertTrue(row.waitForExistence(timeout: UIWait.standard), "missing row")
        let id = traceID ?? row.identifier
        for element in siblings {
            XCTAssertTrue(element.waitForExistence(timeout: UIWait.standard), "missing \(element.identifier)")
        }
        let rowFrame = row.frame
        let resting = siblings.map(\.frame)
        // The held row's own accessibility frame may include the drawn overflow, so its layout bounds are read from
        // the trace (`nominal`, unchanged while held) rather than from XCUITest.
        let held = try holdReading(siblings, on: row, liftInPlace: liftInPlace, in: app)
        for (index, element) in siblings.enumerated() {
            XCTAssertEqual(held[index], resting[index], "\(element.identifier) moved while \(id) was held")
        }
        let trace = try waitForRelease(id, in: app)
        try assertGrowth(trace, id: id, restFill: restFill, size: checksSize ? rowFrame.size : nil)
        return trace
    }

    func assertGrowth(
        _ trace: [PressFeedbackUITests.Sample], id: String, restFill: RestFill, size: CGSize?
    ) throws {
        let rest = try XCTUnwrap(trace.first { !$0.paint.pressed }, "\(id) rest sample").paint
        let grown = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded }, "\(id) never grew").paint
        let restored = try XCTUnwrap(trace.last, "\(id) restored sample").paint
        XCTAssertEqual(rest.painted, rest.nominal, "\(id) rests at its own bounds")
        XCTAssertEqual(rest.opacity, restFill == .kept ? 1 : 0, "\(id) rest fill")
        XCTAssertEqual(grown.nominal, rest.nominal, "\(id) kept its own bounds while held")
        XCTAssertEqual(grown.painted, rest.nominal.insetBy(dx: -1, dy: -1), "\(id) grew 1 pt on every side")
        XCTAssertEqual(grown.overflowPaint, [true, true, true, true], "\(id) paints outside its bounds")
        XCTAssertEqual(grown.radius, rest.radius + 1, accuracy: 0.001)
        XCTAssertEqual(grown.opacity, 1)
        XCTAssertFalse(restored.pressed)
        XCTAssertEqual(restored.painted, rest.painted, "\(id) restored")
        XCTAssertEqual(restored.radius, rest.radius, accuracy: 0.001)
        XCTAssertEqual(restored.opacity, rest.opacity)
        if let size {
            XCTAssertEqual(rest.nominal.width, size.width, accuracy: 1, "\(id) fill spans the row")
            XCTAssertEqual(rest.nominal.height, size.height, accuracy: 1, "\(id) fill spans the row")
        }
    }

    /// One stationary finger on `target` for `holdDuration`, then (unless `liftInPlace`) a drag well clear of it so
    /// the press cancels. `elements` are read once, mid-hold; the read must finish before the finger moves.
    private func holdReading(
        _ elements: [XCUIElement], on target: XCUIElement, liftInPlace: Bool, in app: XCUIApplication
    ) throws -> [CGRect] {
        let frame = target.frame
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let upward = start.y - 180
        let end = liftInPlace ? start : CGPoint(x: start.x, y: upward > app.frame.minY + 20 ? upward : start.y + 180)
        let hold = Self.holdDuration
        let began = Date()
        var held: [CGRect]?
        var readLate = false
        try SynthesizedTouch.perform(
            [
                SynthesizedTouch.Waypoint(point: start, time: 0),
                SynthesizedTouch.Waypoint(point: start, time: hold),
                SynthesizedTouch.Waypoint(point: end, time: hold + 0.15),
                SynthesizedTouch.Waypoint(point: end, time: hold + 0.5),
            ],
            name: "hold \(target.identifier)"
        ) {
            guard held == nil, Date().timeIntervalSince(began) >= Self.readAfter else { return }
            held = elements.map(\.frame)
            readLate = Date().timeIntervalSince(began) >= hold
        }
        XCTAssertFalse(readLate, "the mid-hold read finished after the finger moved")
        return try XCTUnwrap(held, "the neighbours were never read while held")
    }
}
