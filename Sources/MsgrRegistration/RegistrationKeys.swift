import Foundation
import LibSignalClient
import Security

/// The key material one registration attempt sends and, on success, stores.
///
/// Invariants: generated once per attempt and reused unchanged on a registration-lock PIN resubmit (the server sees
/// the same identity key, registration id and password); `identityKey` is LibSignalClient's 33-byte serialized public
/// key (type byte 0x05); `registrationId` is in `RegistrationMaterial.registrationIdRange`; `password` is 32 bytes from
/// `SecRandomCopyBytes`, base64 (44 characters); `encryptedDeviceName` is the `DeviceNameCipher` envelope.
struct RegistrationMaterial: Sendable {
    /// libsignal's registration id range (14 bits, 0 excluded).
    static let registrationIdRange: ClosedRange<Int> = 1 ... 16380
    /// Raw bytes behind `password`.
    static let passwordByteCount = 32

    let identityKeyPair: IdentityKeyPair
    let registrationId: Int
    let password: String
    let encryptedDeviceName: String

    var identityKey: Data {
        identityKeyPair.publicKey.serialize()
    }

    /// Fresh material. LibSignalClient 0.105 exposes no registration-id generator, so the id comes from
    /// `SystemRandomNumberGenerator` (the OS CSPRNG) — a uniform draw, not a crypto primitive.
    static func generate(deviceName: String) throws(RegistrationFailure) -> RegistrationMaterial {
        let pair = IdentityKeyPair.generate()
        var generator = SystemRandomNumberGenerator()
        let registrationId = Int.random(in: registrationIdRange, using: &generator)
        let password = try SecureRandom.bytes(passwordByteCount).base64EncodedString()
        let name: String
        do {
            name = try DeviceNameCipher.encrypt(deviceName, identityKeyPair: pair)
        } catch {
            throw .couldNotGenerateKeys
        }
        return RegistrationMaterial(
            identityKeyPair: pair,
            registrationId: registrationId,
            password: password,
            encryptedDeviceName: name
        )
    }
}

/// `SecRandomCopyBytes`, failing loudly instead of returning zeros.
enum SecureRandom {
    static func bytes(_ count: Int) throws(RegistrationFailure) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw .couldNotGenerateKeys }
        return Data(bytes)
    }
}
