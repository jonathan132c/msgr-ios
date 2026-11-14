import XCTest

/// MSGR-24.2-IOS AC2: every launch `MsgrLaunch` performs carries the logging mitigation. Each launch goes through
/// `MsgrLaunch.configuration(arguments:environment:)` (and no-direct-launch.py keeps every other launch out of
/// UITests/), so these read that configuration directly — no app is launched.
final class LaunchConfigurationTests: XCTestCase {
    func testTheMitigationStopsTheAppProcessActivityLogging() {
        XCTAssertEqual(MsgrLaunch.mitigation, ["OS_ACTIVITY_MODE": "disable"])
    }

    func testTheDefaultLaunchCarriesTheMitigation() {
        let configuration = MsgrLaunch.configuration()

        XCTAssertEqual(configuration.environment["OS_ACTIVITY_MODE"], "disable")
        XCTAssertEqual(configuration.arguments, [])
    }

    func testALaunchWithArgumentsAndEnvironmentKeepsThemAndCarriesTheMitigation() {
        let arguments = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation"]
        let configuration = MsgrLaunch.configuration(arguments: arguments, environment: ["MSGR_PROBE": "1"])

        XCTAssertEqual(configuration.arguments, arguments, "the caller's launch arguments changed")
        XCTAssertEqual(configuration.environment["MSGR_PROBE"], "1", "the caller's environment was dropped")
        XCTAssertEqual(configuration.environment["OS_ACTIVITY_MODE"], "disable")
    }

    func testACallerCannotOverrideTheMitigation() {
        let configuration = MsgrLaunch.configuration(environment: ["OS_ACTIVITY_MODE": "debug"])

        XCTAssertEqual(configuration.environment["OS_ACTIVITY_MODE"], "disable")
    }

    func testARelaunchConfigurationReappliesTheMitigation() {
        let launched = MsgrLaunch.configuration(arguments: ["-msgr-ui-test-store", "pinned"])
        let relaunched = MsgrLaunch.configuration(arguments: launched.arguments, environment: [:])

        XCTAssertEqual(relaunched, launched, "a relaunch without the stored environment lost the mitigation")
    }
}
