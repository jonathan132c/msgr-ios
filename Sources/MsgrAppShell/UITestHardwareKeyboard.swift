#if DEBUG
    import Foundation

    /// DEBUG builds only (MSGR-32.3-IOS): `-msgr-ui-test-hardware-keyboard attached|detached` forces the hardware
    /// keyboard signal in a UI-test launch, because the simulator's own keyboard state is not reliable
    /// (`UITestSoftwareKeyboard`). Without the argument, or outside a UI-test launch, nothing is forced and the live
    /// GameController probe decides. A keyboard launch also sends through the storage-backed
    /// `UITestConversationMessaging`, so a Return-send is observable on screen (`conversationSeams`).
    enum UITestHardwareKeyboard {
        static let argument = "-msgr-ui-test-hardware-keyboard"

        /// The forced answer (`attached` is true, `detached` false), or nil for no override.
        static func override(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool? {
            guard UITestLaunchMode.isActive(arguments: arguments), let index = arguments.firstIndex(of: argument),
                  arguments.indices.contains(index + 1)
            else { return nil }
            switch arguments[index + 1] {
            case "attached": return true
            case "detached": return false
            default: return nil
            }
        }

        /// Whether the launch forces either answer.
        static var isRequested: Bool {
            override() != nil
        }
    }
#endif
