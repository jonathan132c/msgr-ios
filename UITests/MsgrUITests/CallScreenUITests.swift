import UIKit
import XCTest

/// MSGR-8.3-IOS AC-f: the foreground voice call over the DEBUG-only call fixture (`-msgr-ui-test-call relay|direct`,
/// `UITestCallFixture`): the REAL call coordinator and presentation over scripted signaling and a scripted peer
/// connection — no network, no TURN, no WebRTC. Voice call in the seeded conversation opens the sensitive call screen;
/// Mute updates the screen; End terminates the call and returns to the conversation; and the scripted selected
/// candidate pair decides the relayed / direct line. CallWiringTests records the matching media mute/unmute actions.
/// MSGR-8.4-IOS adds Video call over the same fixture (`-msgr-ui-test-camera granted|denied` scripts camera access).
/// Sensitive-screen registration is observed the way ChatListUITests observes the chat list's: Block screenshots
/// defaults on, so the seeded call screen, hosted in a SecureContainer as the `.call` screen, screenshots black
/// (testTheSeededVideoCallScreenIsHostedAsASensitiveScreen); CallScreenRenderTests also pins the `.call`
/// registration of both layouts where SwiftUI publishes it.
final class CallScreenUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testVoiceCallOpensTheCallScreenMuteTogglesTheTrackAndEndReturnsToTheChat() {
        let app = Self.openCall(pair: "relay")

        let name = Self.element("call-peer-name", in: app)
        XCTAssertEqual(name.label, "Mara Okafor")
        let status = Self.element("call-status", in: app)
        Self.wait(for: status, label: "Encrypted · relayed")
        XCTAssertFalse(app.buttons["conversation-voice-call"].isHittable, "the call screen does not cover the chat")

        let mute = app.buttons["call-mute"]
        XCTAssertGreaterThanOrEqual(mute.frame.height, 44)
        XCTAssertGreaterThanOrEqual(mute.frame.width, 44)
        XCTAssertEqual(mute.value as? String, "Microphone on")
        mute.tap()
        Self.wait(for: mute, value: "Microphone off")
        XCTAssertTrue(Self.element("call-self-tile", in: app).label.contains("muted"))
        mute.tap()
        Self.wait(for: mute, value: "Microphone on")

        let end = app.buttons["call-end"]
        XCTAssertGreaterThanOrEqual(end.frame.height, 44)
        end.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: name)
        XCTAssertEqual(
            XCTWaiter.wait(for: [gone], timeout: UIWait.standard),
            .completed,
            "End did not close the call screen"
        )
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard))
    }

    @MainActor
    func testADirectPairReadsDirect() {
        let app = Self.openCall(pair: "direct")

        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · direct")
        let state = Self.element("call-state", in: app)
        XCTAssertTrue(state.label.contains(":"), "a connected call shows its duration, got \(state.label)")
    }

    // MARK: - MSGR-8.4-IOS video

    /// AC4: Video call from the conversation opens the call screen with the peer name, the remote tile, the draggable
    /// self tile, the relayed line and 44 pt Mute / camera / Flip / End; the camera control reaches the call and the
    /// self tile follows; a drag MOVES the self tile (its measured frame changes). No camera frames are needed — the
    /// fixture's scripted peer has no capture device.
    @MainActor
    func testVideoCallShowsTheTilesAccessibleControlsAndADraggableSelfView() {
        let app = Self.openCall(pair: "relay", video: true)

        XCTAssertEqual(Self.element("call-peer-name", in: app).label, "Mara Okafor")
        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · relayed")
        XCTAssertTrue(Self.element("call-peer-tile", in: app).exists, "no remote tile")
        let selfTile = Self.element("call-self-tile", in: app)
        XCTAssertTrue(selfTile.exists, "no self tile")

        for identifier in ["call-mute", "call-camera", "call-flip", "call-end"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.isHittable, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, identifier)
        }

        let camera = app.buttons["call-camera"]
        Self.wait(for: camera, value: "Camera on")
        XCTAssertEqual(camera.label, "Turn camera off")
        camera.tap()
        Self.wait(for: camera, value: "Camera off")
        Self.wait(for: selfTile, labelContaining: "Camera off")
        camera.tap()
        Self.wait(for: camera, value: "Camera on")

        let flip = app.buttons["call-flip"]
        XCTAssertEqual(flip.value as? String, "Front camera")
        flip.tap()
        Self.wait(for: flip, value: "Back camera")

        let before = selfTile.frame
        let start = selfTile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -120, dy: 160)))
        // Bounded on the tile's own measured frame (the layout change), re-read until it settles or the bound passes.
        let deadline = Date().addingTimeInterval(UIWait.standard)
        var after = selfTile.frame
        while abs(after.minX - before.minX) <= 40 || abs(after.minY - before.minY) <= 40, Date() < deadline {
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "the self tile settles")], timeout: 0.1)
            after = selfTile.frame
        }
        XCTAssertGreaterThan(abs(after.minX - before.minX), 40, "dragging did not move the self tile left")
        XCTAssertGreaterThan(abs(after.minY - before.minY), 40, "dragging did not move the self tile down")

        app.buttons["call-end"].tap()
        XCTAssertTrue(Self.element("conversation-title", in: app).waitForExistence(timeout: UIWait.standard))
    }

    @MainActor
    func testAVideoCallOnADirectPairReadsDirect() {
        let app = Self.openCall(pair: "direct", video: true)

        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · direct")
        XCTAssertTrue(Self.element("call-self-tile", in: app).exists)
    }

    /// AC3: camera access denied — the call stays up and audio-usable, the self tile reads Camera off, the camera
    /// control says denied (never on), and Mute still toggles.
    @MainActor
    func testADeniedCameraLeavesAUsableAudioCallShowingCameraOff() {
        let app = Self.openCall(pair: "relay", video: true, camera: "denied")

        let camera = app.buttons["call-camera"]
        Self.wait(for: camera, value: "Camera access denied")
        Self.wait(for: Self.element("call-self-tile", in: app), labelContaining: "Camera off")
        camera.tap()
        Self.wait(for: camera, value: "Camera access denied")

        let mute = app.buttons["call-mute"]
        XCTAssertTrue(mute.isHittable)
        mute.tap()
        Self.wait(for: mute, value: "Microphone off")
        XCTAssertTrue(Self.element("call-peer-name", in: app).exists, "the call ended after a denied camera")
    }

    /// AC4: the seeded video call screen is hosted as a sensitive screen. Block screenshots defaults on (MSGR-4.8-IOS),
    /// so once the call screen is fully up — End hittable, the relayed line read — a screenshot is black over the
    /// coral End button, the Mute icon and the `surface2` camera control, none of which is drawn black.
    @MainActor
    func testTheSeededVideoCallScreenIsHostedAsASensitiveScreen() throws {
        let app = Self.openCall(pair: "relay", video: true)
        Self.wait(for: Self.element("call-status", in: app), label: "Encrypted · relayed")
        let end = app.buttons["call-end"]
        let mute = app.buttons["call-mute"]
        let camera = app.buttons["call-camera"]
        XCTAssertTrue(end.isHittable, "End is not on screen")
        XCTAssertTrue(mute.isHittable, "Mute is not on screen")
        XCTAssertTrue(camera.isHittable, "the camera control is not on screen")
        XCTAssertTrue(Self.element("call-self-tile", in: app).exists, "not the video layout")

        let screenshot = try XCTUnwrap(
            CallScreenshot(XCUIScreen.main.screenshot().image),
            "screenshot not decodable"
        )
        let probes = [
            ("End", CGPoint(x: end.frame.minX + 6, y: end.frame.midY)),
            ("Mute", CGPoint(x: mute.frame.midX, y: mute.frame.midY)),
            ("camera control", CGPoint(x: camera.frame.minX + 6, y: camera.frame.midY)),
        ]
        for (what, point) in probes {
            let rgb = try XCTUnwrap(screenshot.pixel(at: point), "\(what): no pixel at \(point)")
            XCTAssertTrue(
                rgb.allSatisfy { $0 <= 4 },
                "\(what) is visible in a screenshot (\(rgb)): the call screen is not hosted as a sensitive screen"
            )
        }
    }

    // MARK: - Helpers

    @MainActor
    private static func openCall(pair: String, video: Bool = false, camera: String = "granted") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-call", pair,
            "-msgr-ui-test-camera", camera,
        ]
        app.launch()
        let row = app.buttons["chat-row-mara-okafor"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Mara's chat row never appeared")
        row.tap()
        let identifier = video ? "conversation-video-call" : "conversation-voice-call"
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(identifier) button")
        XCTAssertTrue(button.isEnabled, "\(identifier) is disabled in an accepted 1:1 chat")
        button.tap()
        XCTAssertTrue(element("call-peer-name", in: app).waitForExistence(timeout: 10), "the call screen never opened")
        return app
    }

    @MainActor
    private static func wait(for element: XCUIElement, labelContaining text: String) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(text)")
    }

    @MainActor
    private static func wait(for element: XCUIElement, label: String) {
        let predicate = NSPredicate(format: "label == %@", label)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(label)")
    }

    @MainActor
    private static func wait(for element: XCUIElement, value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: UIWait.standard), .completed, "never read \(value)")
    }

    @MainActor
    private static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}

/// A screenshot decoded ONCE into sRGB RGBA bytes, addressed in points (the same decoding ChatListUITests' Bitmap uses
/// for the chat list's black-screenshot check). Shared with CallMinimizeUITests' banner check.
struct CallScreenshot {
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

    /// The red, green and blue channels under `point` (in points; row 0 is the top of the screen).
    func pixel(at point: CGPoint) -> [Int]? {
        let x = Int(point.x * scale)
        let y = Int(point.y * scale)
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let offset = (y * width + x) * 4
        return [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])]
    }
}
