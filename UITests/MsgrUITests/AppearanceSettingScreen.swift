import XCTest

/// MSGR-25.1-IOS: the Settings tab's Appearance control for AppearanceSettingUITests — open it, read which option is
/// selected, choose one — and the measured-render assertion it is judged by (the DEBUG probe's resolved scheme, then
/// the screenshot luminance of the Settings background and of the UIKit tab bar, via `AppearanceScreen`). Every step
/// waits, bounded, on its own element or signal; nothing sleeps.
enum AppearanceSettingScreen {
    static let options = ["system", "light", "dark"]

    @MainActor
    static func option(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["appearance-option-\(name)"]
    }

    /// Opens the Settings tab and waits for the Appearance control.
    @MainActor
    static func open(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.tabBars.buttons["tab-settings"].tap()
        XCTAssertTrue(
            option("system", in: app).waitForExistence(timeout: UIWait.standard),
            "the Appearance control never appeared",
            file: file,
            line: line
        )
    }

    /// The control's options: every `appearance-option-*` button, in any order.
    @MainActor
    static func optionCount(in app: XCUIApplication) -> Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'appearance-option-'")).count
    }

    /// Waits, bounded, until `name` is the one selected option.
    @MainActor
    static func waitForSelected(_ name: String, in app: XCUIApplication) -> Bool {
        let expectations = options.map { other in
            XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "selected == %@", NSNumber(value: other == name)),
                object: option(other, in: app)
            )
        }
        return XCTWaiter.wait(for: expectations, timeout: UIWait.standard) == .completed
    }

    /// Taps `name` and waits for it to read selected.
    @MainActor
    static func choose(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = option(name, in: app)
        XCTAssertTrue(button.waitForExistence(timeout: UIWait.standard), "no \(name) option", file: file, line: line)
        button.tap()
        XCTAssertTrue(waitForSelected(name, in: app), "\(name) never read selected", file: file, line: line)
    }

    /// The resolved scheme (probe) and the measured Settings background + tab bar all read `light` / dark.
    @MainActor
    static func assertRenders(
        light: Bool,
        in app: XCUIApplication,
        _ context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let scheme = light ? "light" : "dark"
        let holds: (Double) -> Bool = {
            light ? $0 > AppearanceScreen.lightFloor : $0 < AppearanceScreen.darkCeiling
        }
        XCTAssertTrue(
            AppearanceScreen.waitForScheme(scheme, in: app),
            "\(context): resolved scheme is not \(scheme)",
            file: file,
            line: line
        )
        let (background, backgroundValue) = AppearanceScreen.waitForLuminance(
            of: AppearanceScreen.backgroundStrip(in: app), holds
        )
        XCTAssertTrue(
            background,
            "\(context): Settings did not render \(scheme) (luminance \(backgroundValue ?? -1))",
            file: file,
            line: line
        )
        let (tabBar, tabBarValue) = AppearanceScreen.waitForLuminance(of: AppearanceScreen.tabBarStrip(in: app), holds)
        XCTAssertTrue(
            tabBar,
            "\(context): the tab bar did not render \(scheme) (luminance \(tabBarValue ?? -1))",
            file: file,
            line: line
        )
    }
}
