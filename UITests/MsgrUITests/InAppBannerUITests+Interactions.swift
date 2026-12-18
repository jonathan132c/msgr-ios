import UIKit
import XCTest

extension InAppBannerUITests {
    /// AC4's plain case: one banner, no further message or touch, gone exactly at the 4 s mark of the hand clock.
    func testSingleBannerWithoutInputExpiresAtFourSeconds() {
        let app = launch()
        send("mara", in: app)
        assertBanner(app, name: "Mara Okafor", body: Self.text)
        advance("3999", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).exists, "expired before 4 s")
        advance("1", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5), "still shown at 4 s")
        XCTAssertFalse(element("conversation-title", in: app).exists, "expiry routed to the conversation")
    }

    func testEntryAndTimerLineFollowClock() throws {
        let app = launch(reduced: false)
        send("mara", in: app)
        try verifyEntryTrajectory(in: app)
        let width = element("banner-card-width", in: app)
        wait(width, predicate: NSPredicate(format: "label.doubleValue > 0"))
        let fullWidth = Double(width.label) ?? 0
        let timer = element("banner-timer-width", in: app)
        wait(timer, predicate: NSPredicate(format: "label.doubleValue > 0"))
        XCTAssertEqual(Double(timer.label) ?? 0, fullWidth, accuracy: 1)
        advance("2000", in: app)
        wait(timer, predicate: NSPredicate(
            format: "label.doubleValue BETWEEN {%f, %f}", fullWidth / 2 - 1, fullWidth / 2 + 1
        ))
        send("second", in: app)
        wait(timer, predicate: NSPredicate(format: "label.doubleValue > %f", fullWidth - 1))
    }

    /// MSGR-11.160-IOS: layout height alone cannot detect the border painting over half of the timer.
    func testTimerLineRetainsTwoVisiblePointsAboveBorder() throws {
        XCTAssertFalse(UIAccessibility.isReduceMotionEnabled, "pixel proof requires system Reduce Motion off")
        let app = launch(reduced: false)
        send("mara", in: app)
        let frames = try entryFrames(in: app)
        let settled = try XCTUnwrap(frames.last)
        XCTAssertEqual(settled.y, 54, accuracy: 0.25)
        XCTAssertEqual(settled.opacity, 1, accuracy: 0.001)
        let width = element("banner-card-width", in: app)
        wait(width, predicate: NSPredicate(format: "label.doubleValue > 0"))
        let fullWidth = try XCTUnwrap(Double(width.label))
        let timer = element("banner-timer-width", in: app)
        wait(timer, predicate: NSPredicate(format: "label.doubleValue > %f", fullWidth - 1))
        try verifyTimerPixels(in: app, progress: 1, name: "full-progress")
        advance("2000", in: app)
        wait(timer, predicate: NSPredicate(
            format: "label.doubleValue BETWEEN {%f, %f}", fullWidth / 2 - 1, fullWidth / 2 + 1
        ))
        try verifyTimerPixels(in: app, progress: 0.5, name: "half-progress")
    }

    func testReduceMotionRemovesTransitionAndTimerLine() throws {
        let app = launch()
        send("mara", in: app)
        let frames = try entryFrames(in: app)
        XCTAssertGreaterThanOrEqual(frames.count, 3)
        for frame in frames {
            XCTAssertEqual(frame.y, 54, accuracy: 0.25)
            XCTAssertEqual(frame.opacity, 1, accuracy: 0.001)
        }
        XCTAssertEqual(element("in-app-banner", in: app).frame.minY, 54, accuracy: 1)
        XCTAssertEqual(element("banner-timer-width", in: app).label, "-1.0")
        advance("4000", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))
    }

    func testHeldTouchPausesAndReleaseResumesRemainingTime() throws {
        let app = launch(extra: ["-msgr-ui-test-banner-advance-while-held"])
        send("mara", in: app)
        // Real input: the fixture advances eight clock seconds only after observing this touch-down.
        app.buttons["in-app-banner-open"].press(forDuration: 1)
        wait(element("banner-held-frames", in: app), predicate: NSPredicate(format: "label.intValue > 0"))
        XCTAssertTrue(element("in-app-banner", in: app).exists)
        XCTAssertFalse(element("conversation-title", in: app).exists, "a hold accidentally opened the chat")
        let encoded = try XCTUnwrap(element("banner-held-screenshot", in: app).value as? String)
        let data = try XCTUnwrap(Data(base64Encoded: encoded))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "rendered-banner-while-contact-held-after-eight-clock-seconds"
        attachment.lifetime = .keepAlways
        add(attachment)
        advance("3999", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).exists)
        advance("1", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).waitForNonExistence(timeout: 5))
    }

    func testCallAndMinimizedCallSuppressAndClearBanner() {
        let app = launch(extra: ["-msgr-ui-test-call", "relay", "-msgr-ui-test-banner-during-call"])
        openConversation("mara-okafor", name: "Mara Okafor", in: app)
        // The banner covers the conversation header, so the call starts from the contact profile's Voice, below it.
        element("conversation-contact-profile", in: app).tap()
        let voice = app.buttons["contact-profile-voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        // A Dad banner is present when the call begins; the full-screen and minimized phases each receive Mara.
        send("dad", in: app)
        XCTAssertTrue(element("in-app-banner", in: app).exists)
        voice.tap()
        XCTAssertTrue(element("call-peer-name", in: app).waitForExistence(timeout: 10))
        wait(element("banner-relay-completed", in: app), label: "2")
        XCTAssertFalse(element("in-app-banner", in: app).exists)
        app.buttons["call-minimize"].tap()
        XCTAssertTrue(element("active-call-banner", in: app).waitForExistence(timeout: 10))
        wait(element("banner-relay-completed", in: app), label: "3")
        XCTAssertFalse(element("in-app-banner", in: app).exists)
    }

    /// MSGR-25.4-IOS: a capture shows the window's backdrop where the secure container is (white in light, black in
    /// dark), so the system appearance is pinned dark, as CallMinimizeUITests does for the call banner.
    func testBannerIsExcludedFromScreenshots() throws {
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        device.appearance = .dark
        for blocking in [false, true] {
            let app = launch(extra: blocking ? ["-msgr-ui-test-banner-screenshots-on"] : [])
            send("mara", in: app)
            let frame = element("in-app-banner", in: app).frame
            let image = try XCTUnwrap(CallScreenshot(XCUIScreen.main.screenshot().image))
            let points = [
                CGPoint(x: frame.minX + 25, y: frame.midY),
                CGPoint(x: frame.midX, y: frame.midY),
                CGPoint(x: frame.maxX - 30, y: frame.midY),
            ]
            for point in points {
                let rgb = try XCTUnwrap(image.pixel(at: point))
                XCTAssertEqual(rgb.allSatisfy { $0 <= 4 }, blocking, "capture protection at \(point)")
            }
            attachScreen(blocking ? "protected-banner" : "unprotected-banner")
            app.terminate()
        }
    }

    private func verifyTimerPixels(in app: XCUIApplication, progress: CGFloat, name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "banner-timer-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let frame = element("in-app-banner", in: app).frame
        let pixels = try BannerTimerPixels(screenshot, screen: app.frame, card: frame)
        let columns = try [CGFloat(0.2), 0.5, 0.8].map {
            try pixels.column(at: frame.minX + frame.width * progress * $0)
        }
        let corners = try [frame.minX + 1, frame.maxX - 1].map {
            try pixels.color(at: CGPoint(x: $0, y: frame.maxY - 1.5))
        }
        let unfilled = try pixels.color(at: CGPoint(x: frame.minX + frame.width * 0.75, y: frame.maxY - 2))
        let report: [String: Any] = [
            "cardBounds": [frame.minX, frame.minY, frame.width, frame.height].map { Double($0) },
            "scale": Double(pixels.scale), "progress": Double(progress),
            "accent": pixels.accent, "surface": pixels.surface, "border": pixels.border,
            "columns": columns, "cornerColors": corners, "unfilledColor": unfilled,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let measurements = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        measurements.name = "banner-timer-\(name)-measurements"
        measurements.lifetime = .keepAlways
        add(measurements)

        // Reject black/protected captures and a surface/border accidentally used as the accent reference.
        XCTAssertGreaterThan(pixels.distance(pixels.accent, pixels.surface), 80)
        XCTAssertGreaterThan(pixels.distance(pixels.accent, pixels.border), 80)
        XCTAssertGreaterThan(pixels.distance(pixels.border, pixels.surface), 8)
        // MSGR-27.13-IOS: the flat accent is monochrome in both themes (light 141A16, dark F2F4F1).
        let spread = (pixels.accent.max() ?? 0) - (pixels.accent.min() ?? 0)
        XCTAssertLessThanOrEqual(spread, 12, "accent is not monochrome: \(pixels.accent)")
        for column in columns {
            try verifyTimerColumn(column, scale: pixels.scale)
        }
        for color in corners {
            XCTAssertGreaterThan(pixels.distance(color, pixels.accent), 80, "accent leaked outside rounded card")
        }
        if progress < 1 {
            XCTAssertLessThanOrEqual(pixels.distance(unfilled, pixels.surface), 8, "half-progress tail is filled")
        }
    }

    private func verifyTimerColumn(_ column: [String: Any], scale: CGFloat) throws {
        let accentRows = try XCTUnwrap(column["accentRows"] as? [Int])
        let borderRows = try XCTUnwrap(column["borderRows"] as? [Int])
        for (rows, height) in [(accentRows, 2.0), (borderRows, 1.0)] {
            let first = try XCTUnwrap(rows.first, "missing rendered band: \(column)")
            let last = try XCTUnwrap(rows.last)
            XCTAssertEqual(rows, Array(first ... last), "band must be contiguous: \(column)")
            XCTAssertEqual(Double(rows.count) / Double(scale), height, accuracy: 1 / Double(scale), "\(column)")
        }
        let accentBottom = try XCTUnwrap(accentRows.last)
        let borderTop = try XCTUnwrap(borderRows.first)
        XCTAssertEqual(Double(borderTop - accentBottom), 1, accuracy: 1, "border must sit directly below timer")
    }

    private func entryFrames(in app: XCUIApplication) throws -> [BannerEntryFrame] {
        let signal = element("banner-entry-frames", in: app)
        wait(signal, label: "complete")
        let json = try XCTUnwrap(signal.value as? String)
        let data = Data(json.utf8)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "banner-presentation-layer-entry-frames"
        attachment.lifetime = .keepAlways
        add(attachment)
        return try JSONDecoder().decode([BannerEntryFrame].self, from: data)
    }

    private func verifyEntryTrajectory(in app: XCUIApplication) throws {
        let frames = try entryFrames(in: app)
        XCTAssertGreaterThan(frames.count, 8, "entry needs multiple measured frames")
        XCTAssertTrue(frames.contains { $0.y < 24 }, "no slide from above was rendered")
        XCTAssertTrue(frames.contains { $0.y > 55 }, "the reference easing's overshoot was not rendered")
        let settled = try XCTUnwrap(frames.reversed().prefix {
            abs($0.y - 54) <= 0.25 && $0.opacity >= 0.999
        }.last, "no rendered final placement")

        // onAppear precedes the render transaction, and on a loaded simulator the first animated frame can land
        // a frame or two later. Fit only that start offset, never duration or easing; expected values come from
        // the HTML. The upper bound is four 60 Hz frames: a passing run fitted 28 ms and the 2026-11-19 nightly
        // started near 37 ms, so the old two-frame cap left ~8 ms of headroom and flaked. Four frames still
        // catches an added start delay of roughly 45 ms or more; testRelayArrivalShowsMaraWithin500msAndTapOpens
        // bounds only gross ingress-to-frame latency (0.5 s including the relay round trip).
        // The frames sampled before the first animated commit still sit at the start (y -66, opacity 0); the
        // easing leaves the start so steeply that one of them, sampled a few ms after the fitted start, lands
        // more than 6 pt off the curve purely by vsync phase. They say only "not started yet", so fit and check
        // from the first frame that moved.
        let moving = Array(frames.drop { $0.y <= -65.5 && $0.opacity <= 0.001 })
        XCTAssertGreaterThan(moving.count, 8, "entry needs multiple measured moving frames")
        let delay = try XCTUnwrap((-33 ... 66).map { Double($0) / 1000 }.min { left, right in
            entryError(moving, delay: left) < entryError(moving, delay: right)
        })
        XCTAssertLessThanOrEqual(sqrt(entryError(moving, delay: delay) / Double(moving.count)), 3)
        for frame in moving {
            XCTAssertEqual(frame.y, expectedEntryY(at: frame.seconds - delay), accuracy: 6)
        }
        let measuredDuration = settled.seconds - delay
        XCTAssertEqual(measuredDuration, 0.320, accuracy: 2.0 / 60, "rendered entry duration")
        let timing = XCTAttachment(string: "render phase: \(delay)s; measured entry: \(measuredDuration)s")
        timing.name = "banner-measured-entry-duration"
        timing.lifetime = .keepAlways
        add(timing)
        attachScreen("banner-after-measured-entry")
    }

    private func entryError(_ frames: [BannerEntryFrame], delay: Double) -> Double {
        frames.reduce(0) { sum, frame in
            let difference = frame.y - expectedEntryY(at: frame.seconds - delay)
            return sum + difference * difference
        }
    }

    private func expectedEntryY(at seconds: Double) -> Double {
        let progress = min(1, max(0, seconds / 0.320))
        var lower = 0.0
        var upper = 1.0
        // Invert cubic-bezier(.2,.9,.3,1.2)'s time coordinate, then evaluate its displacement coordinate.
        for _ in 0 ..< 32 {
            let parameter = (lower + upper) / 2
            if cubic(parameter, first: 0.2, second: 0.3) < progress {
                lower = parameter
            } else {
                upper = parameter
            }
        }
        return 54 - 120 * (1 - cubic((lower + upper) / 2, first: 0.9, second: 1.2))
    }

    private func cubic(_ value: Double, first: Double, second: Double) -> Double {
        let remaining = 1 - value
        return 3 * remaining * remaining * value * first + 3 * remaining * value * value * second +
            value * value * value
    }
}

private struct BannerEntryFrame: Decodable {
    let seconds: Double
    let y: Double
    let opacity: Double
}

/// Reuses the existing sRGB decoder; normalizes physical pixels against the app's screen bounds, independent of
/// UIImage.scale. All scan rows are sampled at physical pixel centers, away from the antialiased card corners.
private struct BannerTimerPixels {
    let image: CallScreenshot
    let scale: CGFloat
    let card: CGRect
    let accent: [Int]
    let surface: [Int]
    let border: [Int]

    @MainActor
    init(_ screenshot: XCUIScreenshot, screen: CGRect, card: CGRect) throws {
        let image = try XCTUnwrap(CallScreenshot(screenshot.image))
        let scale = CGFloat(image.width) / screen.width
        XCTAssertGreaterThanOrEqual(scale, 2, "one-pixel tolerance requires a Retina capture")
        XCTAssertEqual(CGFloat(image.height) / screen.height, scale, accuracy: 0.01)
        XCTAssertEqual(screen.origin, .zero, "pixel coordinates require fullscreen app bounds")
        self.image = image
        self.scale = scale
        self.card = card
        let x = card.minX + card.width * 0.1
        // The -1.5 pt sample is inside the accent both before and after the inset fix.
        accent = try Self.color(image, scale: scale, at: CGPoint(x: x, y: card.maxY - 1.5))
        surface = try Self.color(image, scale: scale, at: CGPoint(x: x, y: card.maxY - 4.5))
        border = try Self.color(image, scale: scale, at: CGPoint(x: x, y: card.maxY - 0.5))
    }

    func color(at point: CGPoint) throws -> [Int] {
        try Self.color(image, scale: scale, at: point)
    }

    func distance(_ left: [Int], _ right: [Int]) -> Int {
        zip(left, right).map { abs($0 - $1) }.max() ?? 0
    }

    func column(at x: CGFloat) throws -> [String: Any] {
        let rows = Int(floor((card.maxY - 5) * scale)) ..< Int(ceil(card.maxY * scale))
        let colors = try rows.map { try color(at: CGPoint(x: x, y: (CGFloat($0) + 0.5) / scale)) }
        let accentRows = zip(rows, colors).filter { distance($0.1, accent) <= 8 }.map(\.0)
        let borderRows = zip(rows, colors).filter { distance($0.1, border) <= 8 }.map(\.0)
        return [
            "x": Double(x), "accentRows": accentRows, "borderRows": borderRows,
            "sampledRows": Array(rows), "sampledColors": colors,
            "accentRowCount": accentRows.count, "borderRowCount": borderRows.count,
            "accentHeight": Double(accentRows.count) / Double(scale),
            "borderHeight": Double(borderRows.count) / Double(scale),
        ]
    }

    private static func color(_ image: CallScreenshot, scale: CGFloat, at point: CGPoint) throws -> [Int] {
        try XCTUnwrap(image.pixel(at: CGPoint(x: point.x * scale / image.scale, y: point.y * scale / image.scale)))
    }
}
