import Foundation
import MsgrAPI
import MsgrCore
import MsgrRegistration
import MsgrSecurity
#if canImport(UIKit)
    import UIKit
#endif

/// The composition root: process-wide dependencies built once at launch.
///
/// `launch` reads `MSGR_BASE_URL` from the app's Info.plist and refuses a non-https value with a fatal error naming
/// the key, before any screen or request exists. The keychain is the real `MsgrKeychain`; only a DEBUG build honours
/// the UI-test launch argument that swaps in an in-memory one (`UITestLaunchMode`). Later tickets hang the
/// authenticated `MsgrClient` here.
struct AppEnvironment: Sendable {
    let baseURL: URL
    let keychain: any KeychainStoring

    /// Built on first access (the first `ShellView`), exactly once.
    static let launch = AppEnvironment(baseURL: MsgrBaseURL.requireFromMainBundle(), keychain: makeKeychain())

    /// An unauthenticated client for the registration routes; device-auth routes need a credential.
    var registrationClient: MsgrClient {
        MsgrClient(baseURL: baseURL)
    }

    /// Reads and writes the registration's Keychain items as one unit.
    var credentialStore: CredentialStore {
        CredentialStore(keychain: keychain)
    }

    /// A fresh registration for this device.
    @MainActor
    func makeRegistrationMachine() -> RegistrationMachine {
        RegistrationMachine(
            client: registrationClient,
            credentialStore: credentialStore,
            deviceName: Self.deviceName
        )
    }

    /// The name sent (encrypted) at registration: the device model ("iPhone"); the user can rename it later.
    @MainActor
    static var deviceName: DeviceName {
        #if canImport(UIKit)
            if let model = DeviceName(UIDevice.current.model) {
                return model
            }
        #endif
        guard let fallback = DeviceName("msgr device") else {
            preconditionFailure("the fallback device name is not blank")
        }
        return fallback
    }

    private static func makeKeychain() -> any KeychainStoring {
        #if DEBUG
            if let keychain = UITestLaunchMode.keychain() {
                return keychain
            }
        #endif
        return MsgrKeychain()
    }
}
