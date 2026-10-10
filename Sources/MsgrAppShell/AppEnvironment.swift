import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrStorage
#if canImport(UIKit)
    import UIKit
#endif

/// The composition root: process-wide dependencies built once at launch.
///
/// `launch` reads `MSGR_BASE_URL` from the app's Info.plist and refuses a non-https value with a fatal error naming
/// the key, before any screen or request exists. The keychain is the real `MsgrKeychain`; only a DEBUG build honours
/// the UI-test launch argument that swaps in an in-memory one (`UITestLaunchMode`). A registered device gets its
/// prekey lifecycle (`makePreKeySetup`): the encrypted database, the protocol store and an authenticated `MsgrClient`
/// behind a `PreKeyManager`.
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

    /// The prekey lifecycle for the registered `credential`, or nil in a UI-test launch (no database, no network).
    /// The database and the authenticated client are built lazily, on the model's first run, so a failure to open the
    /// store leaves the banner up and is retried on the next foreground.
    @MainActor
    func makePreKeySetup(credential: DeviceCredential) -> PreKeySetupModel? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let baseURL = baseURL
        let keychain = keychain
        return PreKeySetupModel {
            let database = try MsgrDatabase.open(at: MsgrDatabase.defaultURL(), keychain: keychain)
            return PreKeyManager(
                store: MsgrSignalProtocolStore(database: database, keychain: keychain),
                client: MsgrClient(baseURL: baseURL, credential: credential)
            )
        }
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
