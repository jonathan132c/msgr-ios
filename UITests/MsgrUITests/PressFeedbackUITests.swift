import UIKit
import XCTest

final class PressFeedbackUITests: XCTestCase, PressTraceReading {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testPrimaryHeldFillGrowsExactlyOnePointAndRestores() throws {
        let app = Self.primaryApp()
        let button = app.buttons["press-primary"]
        let initial = try waitForRest(in: app)
        button.press(forDuration: 0.8)
        let trace = try waitForRelease("press-primary", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed })
        let restored = try XCTUnwrap(trace.last)

        XCTAssertEqual(held.paint.painted, initial.paint.painted.insetBy(dx: -1, dy: -1))
        XCTAssertEqual(held.paint.radius, initial.paint.radius + 1, accuracy: 0.001)
        for id in ["press-above", "press-below"] {
            let sibling = try XCTUnwrap(initial.frames[id], id)
            XCTAssertEqual(held.frames[id], sibling, id)
            XCTAssertEqual(restored.frames[id], sibling, id)
        }
        XCTAssertEqual(restored.paint.painted, initial.paint.painted)
        XCTAssertEqual(restored.paint.radius, initial.paint.radius, accuracy: 0.001)

        let beforeImage = try capture("press-primary-rest", in: app)
        let heldImage = try capture("press-primary-held", in: app)
        let afterImage = try capture("press-primary-restored", in: app)
        let left = initial.paint.nominal.width / 4 + 2
        let right = initial.paint.nominal.width * 3 / 4 + 2
        XCTAssertNotEqual(beforeImage.pixel(at: CGPoint(x: left, y: 4)), beforeImage.pixel(at: CGPoint(x: right, y: 4)))
        for x in [left, right] {
            let interior = CGPoint(x: x, y: 4)
            let overflow = CGPoint(x: x, y: 1.5)
            // Compare edge pixels at the same distance from the outline in both crops.
            let restingEdge = CGPoint(x: x, y: overflow.y + 1)
            for (point, reference) in [(interior, interior), (overflow, restingEdge)] {
                let original = try XCTUnwrap(beforeImage.pixel(at: reference))
                let heldColor = try XCTUnwrap(heldImage.pixel(at: point))
                for (channel, expected) in zip(heldColor, original) {
                    XCTAssertLessThanOrEqual(abs(channel - expected), 2, "Accent fill at \(point)")
                }
            }
            XCTAssertNotEqual(heldImage.pixel(at: overflow), beforeImage.pixel(at: overflow))
            XCTAssertEqual(afterImage.pixel(at: interior), beforeImage.pixel(at: interior))
            XCTAssertEqual(afterImage.pixel(at: overflow), beforeImage.pixel(at: overflow))
        }
    }

    @MainActor
    func testPressKeepsFramePaddingAndHitRegion() throws {
        let app = Self.primaryApp()
        let button = app.buttons["press-primary"]
        let initial = try waitForRest(in: app)
        let interaction = try XCTUnwrap(waitForHits(in: app, gesture: 0).restingHit)
        button.press(forDuration: 0.8)
        let trace = try waitForRelease("press-primary", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
        let frame = try XCTUnwrap(held.frames["button"])
        let label = try XCTUnwrap(held.frames["label"])
        XCTAssertEqual(frame.width, 240)
        XCTAssertEqual(frame.height, 44, accuracy: 0.001)
        XCTAssertEqual(frame, initial.frames["button"])
        XCTAssertEqual(label, initial.frames["label"])
        XCTAssertEqual(labelInsets(label, in: frame), try labelInsets(
            XCTUnwrap(initial.frames["label"]),
            in: XCTUnwrap(initial.frames["button"])
        ))
        XCTAssertEqual(interaction.bounds.size, frame.size)
        XCTAssertEqual(interaction.edgeMembership, [
            true, true, true, true, // Inside each edge midpoint.
            false, false, false, false, // In the painted overflow.
            false, false, false, false, // Inside the bounding box, outside each rounded corner.
        ])
        XCTAssertEqual(try XCTUnwrap(waitForHits(in: app, gesture: 1).heldHit), interaction)
        XCTAssertEqual(held.paint.overflowPaint, [true, true, true, true])

        let activations = app.staticTexts["press-activations"]
        let boundary = app.staticTexts["press-boundary-activations"]
        let center = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        waitForValue("1", of: activations, signal: "center activation")
        holdAndDragOff(from: center, hold: 0.35)
        _ = try waitForRelease("press-primary", in: app, gesture: 2)
        XCTAssertEqual(activations.value as? String, "1", "drag cancellation")

        let edges = [
            HitEdge(name: "left", position: CGVector(dx: 0, dy: 0.5), outward: CGVector(dx: -0.5, dy: 0)),
            HitEdge(name: "right", position: CGVector(dx: 1, dy: 0.5), outward: CGVector(dx: 0.5, dy: 0)),
            HitEdge(name: "top", position: CGVector(dx: 0.5, dy: 0), outward: CGVector(dx: 0, dy: -0.5)),
            HitEdge(name: "bottom", position: CGVector(dx: 0.5, dy: 1), outward: CGVector(dx: 0, dy: 0.5)),
        ]
        for (index, edge) in edges.enumerated() {
            let midpoint = button.coordinate(withNormalizedOffset: edge.position)
            let inside = CGVector(dx: -edge.outward.dx, dy: -edge.outward.dy)
            let expectedActivations = String(index + 2)
            midpoint.withOffset(inside).tap()
            waitForValue(expectedActivations, of: activations, signal: "\(edge.name) inside activates primary")
            midpoint.withOffset(edge.outward).tap()
            waitForValue(String(index + 1), of: boundary, signal: "\(edge.name) overflow activates neighbor")
            XCTAssertEqual(activations.value as? String, expectedActivations, edge.name)
        }
    }

    @MainActor
    func testHeldPressKeepsItsInteractionShapeAtTheEdge() throws {
        let app = Self.primaryApp()
        let button = app.buttons["press-primary"]
        let resting = try waitForRest(in: app)
        let interaction = try XCTUnwrap(waitForHits(in: app, gesture: 0).restingHit)
        let edge = button.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
        let activations = app.staticTexts["press-activations"]
        let boundary = app.staticTexts["press-boundary-activations"]
        edge.withOffset(CGVector(dx: -0.5, dy: 0)).press(forDuration: 0.8)
        let trace = try waitForRelease("press-primary", in: app)
        let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
        XCTAssertEqual(try XCTUnwrap(waitForHits(in: app, gesture: 1).heldHit), interaction)
        XCTAssertEqual(held.frames["button"], resting.frames["button"])
        XCTAssertEqual(held.frames["label"], resting.frames["label"])
        waitForValue("1", of: activations, signal: "inside edge hold activates primary")
        XCTAssertEqual(boundary.value as? String, "0")
        edge.withOffset(CGVector(dx: 0.5, dy: 0)).press(forDuration: 0.8)
        waitForValue("1", of: boundary, signal: "overflow hold activates neighbor")
        XCTAssertEqual(activations.value as? String, "1")
    }

    @MainActor
    func testGhostIconUsesRaisedFillInLightAndDark() throws {
        let schemes = [("light", [233, 236, 230]), ("dark", [31, 38, 42])]
        for (scheme, raised) in schemes {
            let app = Self.conversationApp(scheme: scheme)
            let button = app.buttons["conversation-timer-button"]
            let center = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            holdAndDragOff(from: center)
            let trace = try waitForRelease("conversation-timer-button", in: app)
            let held = try XCTUnwrap(trace.last { $0.paint.pressed && $0.paint.isExpanded })
            let restored = try XCTUnwrap(trace.last)
            XCTAssertEqual(held.paint.overflowPaint, [true, true, true, true])
            XCTAssertEqual(held.paint.radius, restored.paint.radius + 1, accuracy: 0.001)
            XCTAssertFalse(restored.paint.isExpanded)
            let before = try capture("conversation-timer-button-rest", in: app)
            let after = try capture("conversation-timer-button-held", in: app)
            let interior = CGPoint(x: 8, y: held.paint.nominal.height / 2 + 2)
            let color = try XCTUnwrap(after.pixel(at: interior))
            for (actual, expected) in zip(color, raised) {
                XCTAssertLessThanOrEqual(abs(actual - expected), 1)
            }
            XCTAssertNotEqual(try XCTUnwrap(before.pixel(at: interior)), color, "\(scheme) rest fill")
            XCTAssertTrue(button.exists, "Dragging away should cancel opening the timer")
            app.terminate()
        }
    }

    @MainActor
    func testReduceMotionPaintsTheFirstFrameOnPressAndRelease() throws {
        let app = Self.primaryApp(extra: ["-msgr-ui-test-reduce-motion"])
        let initial = try waitForRest(in: app)
        let primaryRest = try capture("press-primary-rest", in: app)
        app.buttons["press-primary"].press(forDuration: 0.8)
        let trace = try waitForRelease("press-primary", in: app)
        let firstPress = try XCTUnwrap(trace.firstIndex { $0.paint.pressed })
        let release = try XCTUnwrap(trace[firstPress...].firstIndex { !$0.paint.pressed })
        let expanded = initial.paint.painted.insetBy(dx: -1, dy: -1)
        XCTAssertEqual(trace[firstPress].paint.painted, expanded)
        XCTAssertEqual(trace[firstPress].paint.radius, initial.paint.radius + 1, accuracy: 0.001)
        XCTAssertEqual(trace[release].paint.painted, initial.paint.painted)
        XCTAssertEqual(trace[release].paint.radius, initial.paint.radius, accuracy: 0.001)
        for sample in trace[firstPress...] {
            let expected = sample.paint.pressed ? expanded : initial.paint.painted
            XCTAssertEqual(sample.paint.painted, expected)
            XCTAssertEqual(sample.paint.opacity, 1)
        }
        let primaryRenders = try firstRenders(
            "press-primary", in: app,
            overflow: CGPoint(x: initial.paint.nominal.midX + 2, y: 1.5)
        )
        XCTAssertTrue(primaryRenders.restored.bytes == primaryRest.bytes, "the original gradient is restored")
        app.terminate()

        let conversation = Self.conversationApp(extra: ["-msgr-ui-test-reduce-motion"], scheme: "light")
        let timer = conversation.buttons["conversation-timer-button"]
        let center = timer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        holdAndDragOff(from: center)
        let ghost = try waitForRelease("conversation-timer-button", in: conversation)
        let firstHeld = try XCTUnwrap(ghost.first { $0.paint.pressed })
        let ghostRest = try XCTUnwrap(ghost.first)
        XCTAssertTrue(firstHeld.paint.isExpanded)
        XCTAssertEqual(firstHeld.paint.radius, ghostRest.paint.radius + 1, accuracy: 0.001)
        for sample in ghost {
            XCTAssertEqual(sample.paint.isExpanded, sample.paint.pressed)
            XCTAssertEqual(
                sample.paint.radius,
                ghostRest.paint.radius + (sample.paint.pressed ? 1 : 0),
                accuracy: 0.001
            )
            XCTAssertEqual(sample.paint.opacity, sample.paint.pressed ? 1 : 0)
        }
        let timerRenders = try firstRenders(
            "conversation-timer-button", in: conversation,
            overflow: CGPoint(x: firstHeld.paint.nominal.midX + 2, y: 1.5)
        )
        let interior = CGPoint(x: 8, y: firstHeld.paint.nominal.height / 2 + 2)
        XCTAssertEqual(timerRenders.held.pixel(at: interior), [233, 236, 230], "light raised fill on touch-down")
        XCTAssertEqual(timerRenders.restored.pixel(at: interior), [246, 247, 244], "screen background on drag-off")
    }

    @MainActor
    private func firstRenders(
        _ id: String, in app: XCUIApplication, overflow: CGPoint
    ) throws -> (held: CallScreenshot, restored: CallScreenshot) {
        let firstHeld = try capture("\(id)-first-held", in: app)
        let held = try capture("\(id)-held", in: app)
        let firstRestored = try capture("\(id)-first-restored", in: app)
        let restored = try capture("\(id)-restored", in: app)
        XCTAssertTrue(firstHeld.bytes == held.bytes, "\(id) first pressed frame matches the settled fill")
        XCTAssertTrue(firstRestored.bytes == restored.bytes, "\(id) first released frame matches the restored fill")
        XCTAssertNotEqual(
            try XCTUnwrap(firstHeld.pixel(at: overflow)),
            try XCTUnwrap(firstRestored.pixel(at: overflow))
        )
        return (firstHeld, firstRestored)
    }
}

extension PressFeedbackUITests {
    func labelInsets(_ label: CGRect, in button: CGRect) -> [CGFloat] {
        [label.minX - button.minX, button.maxX - label.maxX, label.minY - button.minY, button.maxY - label.maxY]
    }

    struct HitEdge {
        let name: String
        let position: CGVector
        let outward: CGVector
    }

    @MainActor
    func waitForRest(in app: XCUIApplication) throws -> Sample {
        let trace = try waitForTrace("press-primary", in: app, signal: "initial primary paint and layout") { samples in
            samples.last?.frames.count == 4
        }
        return try XCTUnwrap(trace.last)
    }

    @MainActor
    private func waitForHits(in app: XCUIApplication, gesture: Int) throws -> Trace {
        let element = app.staticTexts["press-trace-press-primary"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = element.value as? String,
                  let trace = try? JSONDecoder().decode(Trace.self, from: Data(value.utf8))
            else { return false }
            return trace.gesture == gesture && trace.hitGesture == gesture && trace.restingHit != nil
                && (gesture == 0 || trace.heldHit != nil)
        }, object: nil)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: UIWait.standard),
            .completed,
            "hit path for gesture \(gesture)"
        )
        let value = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Trace.self, from: Data(value.utf8))
    }

    @MainActor
    func waitForValue(_ value: String, of element: XCUIElement, signal: String) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: UIWait.standard), .completed, signal)
    }

    @MainActor
    static func primaryApp(extra: [String] = []) -> XCUIApplication {
        MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "empty", "-msgr-ui-test-press-probe", "-msgr-ui-test-press-primary",
        ] + extra)
    }

    @MainActor
    static func conversationApp(extra: [String] = [], scheme: String? = nil) -> XCUIApplication {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered",
            "-msgr-ui-test-chats", "conversation",
            "-msgr-ui-test-press-probe",
            AppearanceScreen.probeArgument,
        ] + extra)
        let chat = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(chat.waitForExistence(timeout: UIWait.standard))
        if let scheme {
            AppearanceSettingScreen.open(in: app)
            AppearanceSettingScreen.choose(scheme, in: app)
            XCTAssertTrue(AppearanceScreen.waitForScheme(scheme, in: app), "resolved \(scheme) appearance")
            AppearanceScreen.showChats(in: app)
        }
        chat.tap()
        XCTAssertTrue(app.buttons["conversation-timer-button"].waitForExistence(timeout: UIWait.standard))
        return app
    }

    struct Sample: Decodable {
        let paint: Paint
        let frames: [String: CGRect]
    }

    struct Interaction: Decodable, Equatable {
        let bounds: CGRect
        let edgeMembership: [Bool]
    }

    struct Trace: Decodable {
        let states: [Bool]
        let samples: [Sample]
        let gesture: Int
        let hitGesture: Int
        let menuPresentationDelay: TimeInterval?
        let restingHit: Interaction?
        let heldHit: Interaction?
    }

    struct Paint: Decodable {
        let pressed: Bool
        let nominal: CGRect
        let painted: CGRect
        let radius: CGFloat
        let opacity: CGFloat
        let overflowPaint: [Bool]

        var isExpanded: Bool {
            painted == nominal.insetBy(dx: -1, dy: -1)
        }
    }
}

protocol PressTraceReading: XCTestCase {}

@MainActor
extension PressTraceReading {
    func capture(_ id: String, in app: XCUIApplication) throws -> CallScreenshot {
        let element = app.staticTexts["press-render-\(id)"]
        XCTAssertTrue(element.waitForExistence(timeout: UIWait.standard), "missing \(id) render")
        let value = try XCTUnwrap(element.value as? String)
        let png = try XCTUnwrap(Data(base64Encoded: value))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = id
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(UIImage(data: png, scale: 2))
        return try XCTUnwrap(CallScreenshot(image))
    }

    func holdAndDragOff(
        from center: XCUICoordinate,
        hold: TimeInterval = 0.8,
        offset: CGVector = CGVector(dx: 0, dy: 180)
    ) {
        // End well beyond the button's tracking tolerance, with a distinct interval before lifting.
        center.press(
            forDuration: hold,
            thenDragTo: center.withOffset(offset),
            withVelocity: .fast,
            thenHoldForDuration: 0.35
        )
    }

    func waitForRelease(
        _ id: String,
        in app: XCUIApplication,
        gesture: Int = 1
    ) throws -> [PressFeedbackUITests.Sample] {
        try waitForTrace(id, in: app, signal: "\(id) held paint and restoration", gesture: gesture) { samples in
            samples.contains { $0.paint.pressed }
                && samples.last.map { !$0.paint.pressed && $0.paint.painted == $0.paint.nominal } == true
        }
    }

    func waitForTrace(
        _ id: String, in app: XCUIApplication, signal: String, gesture: Int = 0,
        isComplete: @escaping ([PressFeedbackUITests.Sample]) -> Bool
    ) throws -> [PressFeedbackUITests.Sample] {
        let label = app.staticTexts["press-trace-\(id)"]
        XCTAssertTrue(label.waitForExistence(timeout: UIWait.standard), signal)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let data = (label.value as? String)?.data(using: .utf8),
                  let trace = try? JSONDecoder().decode(PressFeedbackUITests.Trace.self, from: data)
            else { return false }
            return trace.gesture == gesture && isComplete(trace.samples)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: UIWait.standard), .completed, signal)
        let json = try XCTUnwrap(label.value as? String)
        let data = Data(json.utf8)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = signal
        attachment.lifetime = .keepAlways
        add(attachment)
        return try JSONDecoder().decode(PressFeedbackUITests.Trace.self, from: data).samples
    }
}
