#if DEBUG
    @testable import MsgrAppShell
    import MsgrConversationFeature
    import XCTest

    /// MSGR-4.17-IOS: `-msgr-ui-test-reduce-motion` turns the typing row's reduced-motion override on ONLY in a UI-test
    /// launch, and installing it for any other launch leaves (or puts) the override off.
    @MainActor
    final class UITestReduceMotionTests: XCTestCase {
        private static let uiTest = ["app", "-msgr-ui-test-keychain", "registered"]

        override func tearDown() async throws {
            TypingIndicatorMotion.uiTestReducesMotion = false
        }

        func testOnlyAUITestLaunchThatAsksForItReducesMotion() {
            let forces = UITestLaunchMode.forcesReduceMotion(arguments:)
            XCTAssertTrue(forces(Self.uiTest + ["-msgr-ui-test-reduce-motion"]))
            XCTAssertFalse(forces(Self.uiTest), "a UI-test launch that did not ask")
            XCTAssertFalse(forces(["app", "-msgr-ui-test-reduce-motion"]), "not a UI-test launch")
        }

        func testInstallingTheOverrideFollowsTheLaunch() {
            UITestLaunchMode.installReduceMotionOverride(arguments: Self.uiTest + ["-msgr-ui-test-reduce-motion"])
            XCTAssertTrue(TypingIndicatorMotion.uiTestReducesMotion)
            UITestLaunchMode.installReduceMotionOverride(arguments: Self.uiTest)
            XCTAssertFalse(TypingIndicatorMotion.uiTestReducesMotion, "a launch that did not ask kept the override")
        }
    }
#endif
