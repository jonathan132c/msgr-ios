#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrRegistration
    import MsgrSecurity

    /// DEBUG builds only: lets a UI test pick the app's keychain with a launch argument, so it can show registration
    /// (`-msgr-ui-test-keychain empty`) or the tab shell (`-msgr-ui-test-keychain registered`) without a server and
    /// without touching the simulator's real Keychain. The whole file is compiled out of Release, so no launch
    /// argument can bypass `MsgrKeychain` in a shipped build.
    enum UITestLaunchMode {
        static let argument = "-msgr-ui-test-keychain"

        /// Whether the app was launched by a UI test. The shell then skips everything that would open the real
        /// database or call the server (the prekey upload): the in-memory keychain holds no `dbKey` for the
        /// simulator's `msgr.sqlite`, and a UI test must never reach the live host.
        static func isActive(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            arguments.contains(argument)
        }

        /// The in-memory keychain the launch arguments ask for, or nil to use the real one.
        static func keychain(arguments: [String] = ProcessInfo.processInfo.arguments) -> (any KeychainStoring)? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            switch arguments[index + 1] {
            case "empty":
                return InMemoryKeychain()
            case "registered":
                let keychain = InMemoryKeychain()
                let credential = DeviceCredential(
                    aci: "00000000-0000-4000-8000-000000000001",
                    deviceId: 1,
                    password: "ui-test"
                )
                guard (try? CredentialStore(keychain: keychain).saveForUITests(credential: credential)) != nil else {
                    preconditionFailure("the UI-test registration could not be seeded")
                }
                return keychain
            default:
                return nil
            }
        }
    }
#endif
