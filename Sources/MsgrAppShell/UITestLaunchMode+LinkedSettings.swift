#if DEBUG
    extension UITestLaunchMode {
        /// The seeded credential's device id for a registered `-msgr-ui-test-keychain` launch. MSGR-32.15-IOS:
        /// `registered-linked` is a LINKED device's credential, device 4 (the Linked devices fixture's "iPad"), so the
        /// iPad's own-status card finds itself in that fixture, not the phone (1). Every other mode keeps
        /// `UITestInitialSync`'s id (MSGR-32.13-IOS: device 2 for an initial-sync iPad, else 1).
        static func registeredDeviceId(keychainMode: String, arguments: [String]) -> Int {
            keychainMode == "registered-linked" ? 4 : UITestInitialSync.deviceId(arguments)
        }
    }
#endif
