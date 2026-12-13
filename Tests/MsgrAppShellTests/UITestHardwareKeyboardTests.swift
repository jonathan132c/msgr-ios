#if DEBUG
    @testable import MsgrAppShell
    import XCTest

    /// MSGR-32.3-IOS: `-msgr-ui-test-hardware-keyboard attached|detached` forces the hardware-keyboard signal, only
    /// in a UI-test launch; anything else is no override, so the live GameController probe decides.
    final class UITestHardwareKeyboardTests: XCTestCase {
        private let launch = ["-msgr-ui-test-keychain", "registered"]

        func testAttachedAndDetachedAreForcedInAUITestLaunch() {
            XCTAssertEqual(
                UITestHardwareKeyboard.override(arguments: launch + ["-msgr-ui-test-hardware-keyboard", "attached"]),
                true
            )
            XCTAssertEqual(
                UITestHardwareKeyboard.override(arguments: launch + ["-msgr-ui-test-hardware-keyboard", "detached"]),
                false
            )
        }

        func testNoArgumentOrAnUnknownWordForcesNothing() {
            XCTAssertNil(UITestHardwareKeyboard.override(arguments: launch))
            XCTAssertNil(UITestHardwareKeyboard.override(arguments: launch + ["-msgr-ui-test-hardware-keyboard"]))
            XCTAssertNil(
                UITestHardwareKeyboard.override(arguments: launch + ["-msgr-ui-test-hardware-keyboard", "maybe"])
            )
        }

        func testOutsideAUITestLaunchTheArgumentIsIgnored() {
            XCTAssertNil(UITestHardwareKeyboard.override(arguments: ["-msgr-ui-test-hardware-keyboard", "attached"]))
        }
    }
#endif
