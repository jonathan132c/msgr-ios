import XCTest

/// MSGR-25.1-IOS: the Settings tab's Appearance setting. AC1 — exactly System / Light / Dark, System selected with
/// nothing saved (fresh install, and a reopened store that saved nothing), following the device; AC2 — Light under a
/// dark device and Dark under a light one apply at once, no relaunch; AC3 — System follows the simulated device live,
/// also after switching back to it from Light; AC4 — a chosen Light / Dark survives terminate + relaunch. Every theme
/// assertion is the DEBUG probe's resolved scheme AND a measured render (screenshot luminance of the Settings
/// background and the UIKit tab bar), waited on, never slept for. Kept apart from AppearanceUITests, whose cases
/// scripts/appearance-evidence.sh pins for MSGR-25.4-IOS.
final class AppearanceSettingUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        // The pre-ticket UI suites ran against a dark app; leave the simulator dark for them.
        await MainActor.run { XCUIDevice.shared.appearance = .dark }
        try await super.tearDown()
    }

    /// AC1, fresh install: the three options, exactly; System selected; the app follows the (dark) device.
    @MainActor
    func testFreshInstallShowsExactlyThreeOptionsWithSystemSelectedFollowingTheDevice() {
        let app = AppearanceScreen.launch(appearance: .dark)
        AppearanceSettingScreen.open(in: app)
        for name in AppearanceSettingScreen.options {
            XCTAssertTrue(AppearanceSettingScreen.option(name, in: app).exists, "no \(name) option")
        }
        XCTAssertEqual(AppearanceSettingScreen.optionCount(in: app), 3, "the control is not exactly three options")
        XCTAssertTrue(AppearanceSettingScreen.waitForSelected("system", in: app), "System is not selected")
        AppearanceSettingScreen.assertRenders(light: false, in: app, "fresh install, device dark")

        XCUIDevice.shared.appearance = .light
        AppearanceSettingScreen.assertRenders(light: true, in: app, "fresh install, device light")
    }

    /// AC1, existing install: a store a launch already used, with no choice saved, reopens on System, following the
    /// device it now runs under.
    @MainActor
    func testExistingInstallWithNothingSavedReopensOnSystemFollowingTheDevice() {
        let store = ["-msgr-ui-test-store", "appearance-\(UUID().uuidString)"]
        let app = AppearanceScreen.launch(appearance: .dark, extra: store)
        XCTAssertTrue(AppearanceScreen.waitForScheme("dark", in: app), "the first launch was not dark")
        app.terminate()

        XCUIDevice.shared.appearance = .light
        MsgrLaunch.relaunch(app)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "no Chats")
        AppearanceSettingScreen.open(in: app)
        XCTAssertTrue(AppearanceSettingScreen.waitForSelected("system", in: app), "System is not selected")
        AppearanceSettingScreen.assertRenders(light: true, in: app, "existing install, device light")
    }

    /// AC2: Light under a dark device switches the app light at once; no relaunch between the tap and the assertion.
    @MainActor
    func testChoosingLightUnderADarkDeviceSwitchesImmediately() {
        let app = AppearanceScreen.launch(appearance: .dark)
        AppearanceSettingScreen.open(in: app)
        AppearanceSettingScreen.assertRenders(light: false, in: app, "before choosing Light")
        AppearanceSettingScreen.choose("light", in: app)
        AppearanceSettingScreen.assertRenders(light: true, in: app, "Light under a dark device")
        XCTAssertEqual(app.state, .runningForeground, "the app relaunched or left the foreground")
    }

    /// AC2, the converse: Dark under a light device switches the app dark at once.
    @MainActor
    func testChoosingDarkUnderALightDeviceSwitchesImmediately() {
        let app = AppearanceScreen.launch(appearance: .light)
        AppearanceSettingScreen.open(in: app)
        AppearanceSettingScreen.assertRenders(light: true, in: app, "before choosing Dark")
        AppearanceSettingScreen.choose("dark", in: app)
        AppearanceSettingScreen.assertRenders(light: false, in: app, "Dark under a light device")
        XCTAssertEqual(app.state, .runningForeground, "the app relaunched or left the foreground")
    }

    /// AC3, the driven simulator run: System follows the device live; after Light and back to System it follows
    /// again — the device is dark when System is chosen again, so only a released override reads dark there.
    @MainActor
    func testSystemFollowsTheDeviceLiveIncludingAfterSwitchingBackFromLight() {
        let app = AppearanceScreen.launch(appearance: .light)
        AppearanceSettingScreen.open(in: app)
        AppearanceSettingScreen.assertRenders(light: true, in: app, "System, device light")

        XCUIDevice.shared.appearance = .dark
        AppearanceSettingScreen.assertRenders(light: false, in: app, "System, device toggled dark")

        AppearanceSettingScreen.choose("light", in: app)
        AppearanceSettingScreen.assertRenders(light: true, in: app, "Light over a dark device")

        AppearanceSettingScreen.choose("system", in: app)
        AppearanceSettingScreen.assertRenders(light: false, in: app, "back to System, device dark")

        XCUIDevice.shared.appearance = .light
        AppearanceSettingScreen.assertRenders(light: true, in: app, "back to System, device toggled light")
        XCTAssertEqual(app.state, .runningForeground, "the app relaunched or left the foreground")
    }

    /// AC4: Dark chosen under a light device is restored after terminate + relaunch, on the first screen.
    @MainActor
    func testChosenDarkSurvivesARelaunch() {
        assertChoiceSurvivesRelaunch(choice: "dark", device: .light)
    }

    /// AC4: Light chosen under a dark device is restored after terminate + relaunch.
    @MainActor
    func testChosenLightSurvivesARelaunch() {
        assertChoiceSurvivesRelaunch(choice: "light", device: .dark)
    }

    // MARK: - Helpers

    /// Chooses `choice` while the device reads the opposite, relaunches onto the same pinned store, and asserts the
    /// restored theme — device-following would render the opposite — and the control showing `choice` selected.
    @MainActor
    private func assertChoiceSurvivesRelaunch(
        choice: String,
        device: XCUIDevice.Appearance,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let light = choice == "light"
        let store = ["-msgr-ui-test-store", "appearance-\(UUID().uuidString)"]
        let app = AppearanceScreen.launch(appearance: device, extra: store)
        AppearanceSettingScreen.open(in: app, file: file, line: line)
        AppearanceSettingScreen.choose(choice, in: app, file: file, line: line)
        AppearanceSettingScreen.assertRenders(light: light, in: app, "\(choice) chosen", file: file, line: line)
        app.terminate()

        MsgrLaunch.relaunch(app)
        XCTAssertTrue(
            app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard),
            "no Chats",
            file: file,
            line: line
        )
        XCTAssertTrue(
            AppearanceScreen.waitForScheme(choice, in: app),
            "the first screen after the relaunch is not \(choice)",
            file: file,
            line: line
        )
        AppearanceSettingScreen.open(in: app, file: file, line: line)
        XCTAssertTrue(
            AppearanceSettingScreen.waitForSelected(choice, in: app),
            "the control did not restore \(choice)",
            file: file,
            line: line
        )
        AppearanceSettingScreen.assertRenders(light: light, in: app, "\(choice) after relaunch", file: file, line: line)
    }
}
