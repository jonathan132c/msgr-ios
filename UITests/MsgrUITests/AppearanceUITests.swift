import XCTest

/// MSGR-25.4-IOS AC1 / AC2: with no appearance choice saved the app follows the simulator's system appearance — at
/// launch (fresh, and a store a dark-only launch already used) and live, mid-session, without a relaunch. Each test
/// asserts the resolved scheme (the DEBUG `ui-test-appearance` probe) AND a measured render (screenshot luminance of
/// the chat list's background and of the UIKit tab bar), waiting on those signals, never a fixed sleep.
final class AppearanceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        // The pre-ticket UI suites ran against a dark app; leave the simulator dark for them.
        await MainActor.run { XCUIDevice.shared.appearance = .dark }
        try await super.tearDown()
    }

    /// AC1, fresh install, light: the light theme renders.
    @MainActor
    func testFreshLaunchUnderLightSystemAppearanceRendersLight() {
        let app = AppearanceScreen.launch(appearance: .light)
        assertRenders(light: true, in: app)
    }

    /// AC1, fresh install, dark: the dark theme renders.
    @MainActor
    func testFreshLaunchUnderDarkSystemAppearanceRendersDark() {
        let app = AppearanceScreen.launch(appearance: .dark)
        assertRenders(light: false, in: app)
    }

    /// AC1, an install upgraded from the dark-only build: there is no stored appearance to migrate, so a store a
    /// previous (dark) launch created and used, reopened under a light system appearance, renders light.
    @MainActor
    func testExistingStoreRelaunchedUnderLightSystemAppearanceRendersLight() {
        let store = ["-msgr-ui-test-store", "appearance-\(UUID().uuidString)"]
        let app = AppearanceScreen.launch(appearance: .dark, extra: store)
        XCTAssertTrue(AppearanceScreen.waitForScheme("dark", in: app), "the first launch was not dark")
        AppearanceScreen.turnOffBlockScreenshots(in: app)
        app.terminate()

        XCUIDevice.shared.appearance = .light
        MsgrLaunch.relaunch(app)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "no Chats")
        assertRenders(light: true, in: app, blockScreenshotsAlreadyOff: true)
    }

    /// AC2: the device's appearance changes while the app is open; the theme follows live, with no relaunch.
    @MainActor
    func testMidSessionAppearanceToggleSwitchesThemeLive() {
        let app = AppearanceScreen.launch(appearance: .light)
        assertRenders(light: true, in: app)

        XCUIDevice.shared.appearance = .dark
        XCTAssertTrue(AppearanceScreen.waitForScheme("dark", in: app), "the resolved scheme never followed to dark")
        XCTAssertEqual(app.state, .runningForeground, "the app relaunched or left the foreground")
        let (background, backgroundValue) = AppearanceScreen.waitForLuminance(
            of: AppearanceScreen.backgroundStrip(in: app)
        ) { $0 < AppearanceScreen.darkCeiling }
        XCTAssertTrue(background, "the chat list did not re-render dark (luminance \(backgroundValue ?? -1))")
        let (tabBar, tabBarValue) = AppearanceScreen.waitForLuminance(
            of: AppearanceScreen.tabBarStrip(in: app)
        ) { $0 < AppearanceScreen.darkCeiling }
        XCTAssertTrue(tabBar, "the UIKit tab bar kept its light colors (luminance \(tabBarValue ?? -1))")

        XCUIDevice.shared.appearance = .light
        XCTAssertTrue(AppearanceScreen.waitForScheme("light", in: app), "the resolved scheme never returned to light")
        let (back, backValue) = AppearanceScreen.waitForLuminance(
            of: AppearanceScreen.tabBarStrip(in: app)
        ) { $0 > AppearanceScreen.lightFloor }
        XCTAssertTrue(back, "the tab bar did not return to light (luminance \(backValue ?? -1))")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Helpers

    /// The probe's scheme, then the measured tab bar and (with Block screenshots off) chat list background.
    @MainActor
    private func assertRenders(
        light: Bool,
        in app: XCUIApplication,
        blockScreenshotsAlreadyOff: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let scheme = light ? "light" : "dark"
        let holds: (Double) -> Bool = {
            light ? $0 > AppearanceScreen.lightFloor : $0 < AppearanceScreen.darkCeiling
        }
        XCTAssertTrue(
            AppearanceScreen.waitForScheme(scheme, in: app),
            "resolved scheme is not \(scheme)",
            file: file,
            line: line
        )
        let (tabBar, tabBarValue) = AppearanceScreen.waitForLuminance(of: AppearanceScreen.tabBarStrip(in: app), holds)
        XCTAssertTrue(tabBar, "tab bar is not \(scheme) (luminance \(tabBarValue ?? -1))", file: file, line: line)
        if !blockScreenshotsAlreadyOff {
            AppearanceScreen.turnOffBlockScreenshots(in: app)
        }
        AppearanceScreen.showChats(in: app)
        let (list, listValue) = AppearanceScreen.waitForLuminance(of: AppearanceScreen.backgroundStrip(in: app), holds)
        XCTAssertTrue(list, "chat list is not \(scheme) (luminance \(listValue ?? -1))", file: file, line: line)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "appearance-\(scheme)-chat-list"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
