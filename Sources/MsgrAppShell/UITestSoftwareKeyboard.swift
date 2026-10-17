#if DEBUG && canImport(UIKit)
    import Foundation
    import UIKit

    /// DEBUG builds only, and only for a `-msgr-ui-test-scroll` UI-test launch (MSGR-4.12-IOS): keeps the SOFTWARE
    /// keyboard on screen when the simulator has the Mac's keyboard attached as a hardware keyboard. Simulator.app
    /// attaches it to any device without its own "Connect Hardware Keyboard" preference, and iOS then never draws the
    /// software keyboard — so the scrolling regressions, which measure the list around the keyboard, would see none
    /// (measured on iOS 17.5: the first run after a fresh boot had it, every later run did not).
    ///
    /// UIKit's keyboard turns its automatic minimization off for this process, the same switch UI-test tools (KIF,
    /// WebDriverAgent) use. It is a private UIKit property, so it is looked up by name and skipped when absent; it
    /// changes nothing about what the app does with the keyboard, and the whole file is compiled out of Release.
    @MainActor
    enum UITestSoftwareKeyboard {
        static func keepVisibleIfRequested() {
            guard UITestConversationMessaging.isActive,
                  let type = NSClassFromString("UIKeyboardImpl") as? NSObject.Type,
                  let keyboard = type.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue()
                  as? NSObject,
                  keyboard.responds(to: NSSelectorFromString("setAutomaticMinimizationEnabled:"))
            else { return }
            keyboard.setValue(false, forKey: "automaticMinimizationEnabled")
        }
    }
#endif
