import XCTest

/// The ONE way a UI test launches msgr (MSGR-24.2-IOS). The app under test crashed 7 to 25 s into UI runs with
/// EXC_BAD_ACCESS in XCTAutomationSupport's `runtime_issue_os_log_fault_callback`, below
/// `__LIBTRACE_CLIENT_QUARANTINED_DUE_TO_HIGH_LOGGING_VOLUME__`: the in-process automation support (element
/// attributes, query snapshots, accessibility signposts) logs so much that unified logging quarantines the process,
/// and the quarantine path crashes it. Every launch here carries `mitigation`, which turns the app process's
/// os_log / os_activity off, so a UI-test launch can no longer reach that volume; nothing changes outside a UI test.
///
/// `scripts/ci/no-direct-launch.py` (in `make gate`) refuses any `XCUIApplication(` or `.launch()` in UITests/
/// outside this file, and LaunchConfigurationTests reads `configuration(arguments:environment:)` — the builder every
/// launch below uses — to pin the mitigation.
enum MsgrLaunch {
    /// The launch environment that stops the app process's activity logging while it is under test.
    static let mitigation = ["OS_ACTIVITY_MODE": "disable"]

    /// A launch's arguments and environment, exactly as `XCUIApplication` receives them.
    struct Configuration: Equatable {
        var arguments: [String]
        var environment: [String: String]
    }

    /// The caller's arguments unchanged, and its environment with the mitigation laid over it — a caller can add
    /// variables but never drop or override the mitigation.
    static func configuration(arguments: [String] = [], environment: [String: String] = [:]) -> Configuration {
        Configuration(arguments: arguments, environment: environment.merging(mitigation) { _, mitigated in mitigated })
    }

    /// Builds the app under test, applies `configuration(arguments:environment:)` and launches it.
    @MainActor
    @discardableResult
    static func app(arguments: [String] = [], environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        start(app, configuration(arguments: arguments, environment: environment))
        return app
    }

    /// Launches an app this helper built again (after `terminate()`), with the arguments it was launched with and the
    /// mitigation re-applied.
    @MainActor
    static func relaunch(_ app: XCUIApplication) {
        start(app, configuration(arguments: app.launchArguments, environment: app.launchEnvironment))
    }

    @MainActor
    private static func start(_ app: XCUIApplication, _ configuration: Configuration) {
        app.launchArguments = configuration.arguments
        app.launchEnvironment = configuration.environment
        app.launch()
    }
}
