import XCTest

/// MSGR-4.28-IOS: launching or foregrounding msgr, with no in-app audio feature started, never leaves its shared
/// audio session in a non-mixable category — the state in which anything taking the session pauses another app's music
/// or video. A fresh app process is launched, backgrounded and foregrounded for real, with the chat list and then a
/// conversation on screen, and the app's LIVE category is read through the DEBUG `ui-test-audio-category` probe
/// (`UITestAudioSessionProbeView`) — nothing resets it first. Red when the launch path leaves the process default
/// `.soloAmbient` (the pre-fix tree), or when any launch or foreground code sets `.playback` / `.soloAmbient` /
/// `.playAndRecord` / `.record`. Every wait is a bounded predicate on the probe's label, never a fixed sleep.
final class LaunchAudioSessionUITests: XCTestCase {
    private static let ambient = "AVAudioSessionCategoryAmbient"
    private static let maraRow = "chat-row-mara-okafor"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchAndForegroundLeaveTheAudioSessionMixable() {
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", "conversation", "-msgr-ui-test-audio-probe",
        ])
        XCTAssertTrue(app.buttons[Self.maraRow].waitForExistence(timeout: UIWait.standard), "no chat list")
        assertMixable(app, "after launch, on the chat list")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: UIWait.standard), "the app never backgrounded")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: UIWait.standard), "the app never foregrounded")
        XCTAssertTrue(app.buttons[Self.maraRow].waitForExistence(timeout: UIWait.standard), "no chat list")
        assertMixable(app, "after foregrounding, on the chat list")

        app.buttons[Self.maraRow].tap()
        XCTAssertTrue(app.buttons["conversation-back"].waitForExistence(timeout: UIWait.standard), "no conversation")
        assertMixable(app, "with a conversation on screen")
    }

    @MainActor
    private func assertMixable(_ app: XCUIApplication, _ moment: String) {
        let probe = app.descendants(matching: .any)["ui-test-audio-category"].firstMatch
        let isAmbient = NSPredicate(format: "label == %@", Self.ambient)
        let mixable = XCTNSPredicateExpectation(predicate: isAmbient, object: probe)
        let result = XCTWaiter.wait(for: [mixable], timeout: UIWait.standard)
        XCTAssertEqual(
            result, .completed,
            "the audio session read \(probe.exists ? probe.label : "<no probe>") \(moment), not the mixable .ambient"
        )
    }
}
