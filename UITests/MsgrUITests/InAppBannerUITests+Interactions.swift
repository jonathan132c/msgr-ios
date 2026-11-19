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

    func testBannerIsExcludedFromScreenshots() throws {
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
        let delay = try XCTUnwrap((-33 ... 66).map { Double($0) / 1000 }.min { left, right in
            entryError(frames, delay: left) < entryError(frames, delay: right)
        })
        XCTAssertLessThanOrEqual(sqrt(entryError(frames, delay: delay) / Double(frames.count)), 3)
        for frame in frames {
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
