import Foundation
import LibSignalClient
import MsgrAPI
import MsgrSecurity

/// What the app shows at launch.
public enum LaunchState: Equatable, Sendable {
    /// No complete registration is stored: show registration.
    case needsRegistration
    /// Protected storage cannot be read yet: wait and retry without offering registration.
    case unavailable
    /// A complete registration is stored: show the tab shell.
    case registered(DeviceCredential)
}

/// A fixed diagnostic identifier, independent of every credential value and underlying error description.
public enum LaunchReason: String, Equatable, Sendable {
    case protectedDataUnavailable
    case readFailed
    case registrationMissing
    case registrationInvalid
    case registered
}

/// The routing decision and its payload-free reason from the SAME read, so diagnostics never perform another read.
public struct LaunchInspection: Equatable, Sendable {
    public let state: LaunchState
    public let reason: LaunchReason
}

/// Writes and reads the registration's Keychain items as one unit, and decides launch routing from them.
///
/// Invariants:
/// - All or none: `save` clears the three items, writes `identityKeyPair`, then `registrationId`, then
///   `deviceCredential` LAST — the credential is the commit marker, so a process killed mid-write leaves at most keys
///   without a credential, which reads as "not registered". Any failed write deletes all three before throwing.
/// - A credential without a deserializable identity key pair and an in-range registration id, or one that does not
///   decode, is corrupt: `launchState()` deletes all three items and reports `.needsRegistration`.
/// - Only the `KeychainStoring` seam is touched; nothing is cached in memory or logged.
public struct CredentialStore: Sendable {
    /// The items one registration owns, in write order (credential last).
    static let registrationItems: [KeychainItem] = [.identityKeyPair, .registrationId, .deviceCredential]

    private let keychain: any KeychainStoring

    public init(keychain: any KeychainStoring) {
        self.keychain = keychain
    }

    /// Stores one completed registration atomically (see the type's invariants).
    func save(
        credential: DeviceCredential,
        identityKeyPair: IdentityKeyPair,
        registrationId: Int
    ) throws(RegistrationFailure) {
        do {
            let encoded = try JSONEncoder().encode(StoredCredential(credential))
            clear()
            try keychain.set(identityKeyPair.serialize(), for: .identityKeyPair)
            try keychain.set(Data(String(registrationId).utf8), for: .registrationId)
            try keychain.set(encoded, for: .deviceCredential)
        } catch {
            clear()
            throw .couldNotSaveCredential
        }
    }

    /// `.registered` only for a complete, well-formed registration; anything partial or corrupt is deleted.
    ///
    /// A Keychain READ error (for example the item is not accessible yet) deletes nothing and reports
    /// `.unavailable`, so a transient failure neither destroys a good credential nor offers registration.
    /// The protected-data preflight prevents a locked launch from interpreting inaccessible items as missing.
    public func launchState(protectedDataAvailable: Bool = true) -> LaunchState {
        inspectLaunch(protectedDataAvailable: protectedDataAvailable).state
    }

    /// Performs the normal launch check once and adds only a fixed reason. It preserves the routing/storage policy.
    public func inspectLaunch(protectedDataAvailable: Bool = true) -> LaunchInspection {
        guard protectedDataAvailable else {
            return LaunchInspection(state: .unavailable, reason: .protectedDataUnavailable)
        }
        let credentialData: Data?
        let pairData: Data?
        let registrationIdData: Data?
        do {
            credentialData = try keychain.get(.deviceCredential)
            pairData = try keychain.get(.identityKeyPair)
            registrationIdData = try keychain.get(.registrationId)
        } catch {
            return LaunchInspection(state: .unavailable, reason: .readFailed)
        }
        guard let credentialData else {
            return LaunchInspection(state: .needsRegistration, reason: .registrationMissing)
        }
        guard let stored = try? JSONDecoder().decode(StoredCredential.self, from: credentialData),
              let pairData, (try? IdentityKeyPair(bytes: pairData)) != nil,
              let registrationIdData,
              let registrationIdText = String(bytes: registrationIdData, encoding: .utf8),
              let registrationId = Int(registrationIdText),
              RegistrationMaterial.registrationIdRange.contains(registrationId)
        else {
            clear()
            return LaunchInspection(state: .needsRegistration, reason: .registrationInvalid)
        }
        return LaunchInspection(state: .registered(stored.credential), reason: .registered)
    }

    /// Best-effort delete of every registration item.
    public func clear() {
        for item in Self.registrationItems.reversed() {
            try? keychain.delete(item)
        }
    }

    #if DEBUG
        /// DEBUG only, for the UI-test launch seam: stores `credential` with a freshly generated identity key pair and
        /// registration id, so the app routes straight to the tab shell without a server. Compiled out of Release.
        public func saveForUITests(credential: DeviceCredential) throws(RegistrationFailure) {
            var generator = SystemRandomNumberGenerator()
            try save(
                credential: credential,
                identityKeyPair: IdentityKeyPair.generate(),
                registrationId: Int.random(in: RegistrationMaterial.registrationIdRange, using: &generator)
            )
        }
    #endif
}

/// The `deviceCredential` item's JSON (see `KeychainItem.deviceCredential`); keeps `DeviceCredential` non-Codable.
private struct StoredCredential: Codable {
    let aci: String
    let deviceId: Int
    let password: String

    init(_ credential: DeviceCredential) {
        aci = credential.aci
        deviceId = credential.deviceId
        password = credential.password
    }

    var credential: DeviceCredential {
        DeviceCredential(aci: aci, deviceId: deviceId, password: password)
    }
}
