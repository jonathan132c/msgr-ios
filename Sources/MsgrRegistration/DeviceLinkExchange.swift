import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore

/// What the phone handed this new device inside the opened provisioning envelope (MSGR-32.2-IOS), as plain values —
/// MsgrRegistration never imports MsgrProtocol, so the shell maps MsgrProtocol's `ValidatedProvisioning` into it.
/// Its description is redacted: the identity key pair and the link code are secrets.
public struct LinkedAccount: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The account's aci, lowercased.
    public let aci: String
    /// `IdentityKeyPair.serialize()` bytes.
    public let identityKeyPair: Data
    public let linkCode: String
    public let profileKey: Data?

    public init(aci: String, identityKeyPair: Data, linkCode: String, profileKey: Data?) {
        self.aci = aci.lowercased()
        self.identityKeyPair = identityKeyPair
        self.linkCode = linkCode
        self.profileKey = profileKey
    }

    public var description: String {
        "LinkedAccount(<redacted>)"
    }

    /// `dump` walks the mirror, not `description`: no children, so the identity key pair and the link code never print.
    public var customMirror: Mirror {
        Mirror(self, children: [], displayStyle: .struct)
    }
}

/// Why spending the link code did not end in a stored linked credential. Never wraps `MsgrAPIError` (its `.http` body
/// is server text), carries no secret, and every case but `.couldNotRollBack` means NOTHING was stored.
public enum DeviceLinkExchangeFailure: Error, Equatable, Sendable {
    /// 409 `DEVICE_LIMIT`: the account already has 5 devices.
    case deviceLimit
    /// 410 `LINK_CODE_USED` / `LINK_CODE_EXPIRED`, or 404 `LINK_CODE_NOT_FOUND`.
    case codeRefused
    /// Any other failed request (offline, timeout, 5xx, 429).
    case network
    /// The server answered for another account than the envelope named.
    case aciMismatch
    /// The answer is not a linked device (`deviceId` below 2) or did not decode.
    case invalidResponse
    /// The envelope's identity key pair does not deserialize.
    case invalidIdentity
    /// The material could not be generated or the Keychain refused a write (everything was rolled back).
    case couldNotSave
    /// The Keychain refused the credential AND restoring the profile key it replaced failed too: the one case where the
    /// phone's profile key may remain in `local_profile` (no credential was stored). Reported, never swallowed.
    case couldNotRollBack
}

/// The material this device sends with the link code (MSGR-32.2-IOS): a fresh registration id
/// (`RegistrationMaterial.registrationIdRange`), a 32-byte `SecRandomCopyBytes` password as base64 (44 characters) and
/// the device name sealed by `DeviceNameCipher` under the RECEIVED identity key pair — exactly what a registration
/// generates, minus the identity key, which the phone owns.
struct LinkedDeviceMaterial: Sendable {
    let registrationId: Int
    let password: String
    let encryptedDeviceName: String

    static func generate(
        deviceName: String,
        identityKeyPair: IdentityKeyPair
    ) throws(DeviceLinkExchangeFailure) -> LinkedDeviceMaterial {
        var generator = SystemRandomNumberGenerator()
        let registrationId = Int.random(in: RegistrationMaterial.registrationIdRange, using: &generator)
        do {
            let password = try SecureRandom.bytes(RegistrationMaterial.passwordByteCount).base64EncodedString()
            let name = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: identityKeyPair)
            return LinkedDeviceMaterial(registrationId: registrationId, password: password, encryptedDeviceName: name)
        } catch {
            throw .couldNotSave
        }
    }
}

/// The new device's `PUT /devices/link` exchange (MSGR-32.2-IOS; mirrors msgr-desktop MSGR-12.6-DESKTOP's link step).
///
/// Invariants:
/// - Nothing is written before the server's answer is validated: the response's aci (compared lowercased) must equal
///   the envelope's (`.aciMismatch`) and its `deviceId` must be at least 2, the server schema's minimum
///   (`.invalidResponse`). 409, 410 / 404, a transport failure and both refusals leave the Keychain and the profile
///   store untouched.
/// - Then, in order: the phone's profile key (when present) through `saveProfileKey`, then `CredentialStore.save` —
///   identity key pair, registration id, device credential LAST. A failed credential save hands `restoreProfileKey`
///   the key `saveProfileKey` replaced and throws `.couldNotSave`, so no partial link remains; if that restore throws
///   too, `.couldNotRollBack` says so instead of reporting a clean failure.
/// - The identity private key exists only in the Keychain afterwards; nothing here logs (no_logging_of_secrets).
public struct DeviceLinkExchange: Sendable {
    /// The server schema's smallest linked device id (the primary is 1).
    public static let minimumLinkedDeviceId = 2

    let client: MsgrClient
    let credentialStore: CredentialStore
    let deviceName: DeviceName

    /// `client` is unauthenticated (the new device has no credential yet).
    public init(client: MsgrClient, credentialStore: CredentialStore, deviceName: DeviceName) {
        self.client = client
        self.credentialStore = credentialStore
        self.deviceName = deviceName
    }

    /// Spends `account.linkCode` and, once the answer is validated, stores the linked registration. `saveProfileKey`
    /// returns the key it replaced (nil when none), which a failed credential save hands back to `restoreProfileKey`.
    public func link(
        _ account: LinkedAccount,
        saveProfileKey: @Sendable (Data) throws -> Data?,
        restoreProfileKey: @Sendable (Data?) throws -> Void
    ) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
        guard let pair = try? IdentityKeyPair(bytes: account.identityKeyPair) else { throw .invalidIdentity }
        let material = try LinkedDeviceMaterial.generate(deviceName: deviceName.value, identityKeyPair: pair)
        let request = LinkDeviceRequest(
            linkCode: account.linkCode,
            registrationId: material.registrationId,
            device: LinkDeviceRequest.Device(name: material.encryptedDeviceName, password: material.password)
        )
        let response: LinkDeviceResponse
        do throws(MsgrAPIError) {
            response = try await client.linkDevice(request)
        } catch {
            throw Self.failure(error)
        }
        guard response.aci.lowercased() == account.aci else { throw .aciMismatch }
        guard response.deviceId >= Self.minimumLinkedDeviceId else { throw .invalidResponse }
        let credential = DeviceCredential(aci: account.aci, deviceId: response.deviceId, password: material.password)
        var replacedProfileKey: Data?
        if let profileKey = account.profileKey {
            do {
                replacedProfileKey = try saveProfileKey(profileKey)
            } catch {
                throw .couldNotSave
            }
        }
        do throws(RegistrationFailure) {
            try credentialStore.save(
                credential: credential, identityKeyPair: pair, registrationId: material.registrationId
            )
        } catch {
            if account.profileKey != nil {
                do {
                    try restoreProfileKey(replacedProfileKey)
                } catch {
                    throw .couldNotRollBack
                }
            }
            throw .couldNotSave
        }
        return credential
    }

    private static func failure(_ error: MsgrAPIError) -> DeviceLinkExchangeFailure {
        switch error {
        case .http(status: 409, body: _), .mismatchedDevices: .deviceLimit
        case .http(status: 404, body: _), .http(status: 410, body: _), .staleDevices: .codeRefused
        case .undecodableResponse: .invalidResponse
        default: .network
        }
    }
}
