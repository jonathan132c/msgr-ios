import Foundation
import LibSignalClient

/// Encrypts the device name sent at registration, so the server stores only an opaque string.
///
/// Wire format (version 1), base64 of: `0x01 || nonce (12 bytes) || AES-256-GCM-SIV ciphertext + 16-byte tag`, where
/// key = HKDF-SHA256(ikm: the identity private key's serialized bytes, salt: empty, info: "msgr-device-name-v1", 32
/// bytes) and the associated data is empty. Every primitive is LibSignalClient's (`hkdf`, `Aes256GcmSiv`); the nonce
/// comes from `SecRandomCopyBytes`. Only a holder of the identity key pair (this device, later its linked devices)
/// can decrypt. This is a new msgr wire format: Android and linked devices must implement the same envelope.
public enum DeviceNameCipher {
    /// The envelope's leading version byte.
    public static let version: UInt8 = 1
    /// The AES-GCM-SIV nonce length.
    public static let nonceLength = 12
    static let info = Data("msgr-device-name-v1".utf8)

    /// Why an envelope could not be produced or opened. Carries no plaintext.
    public enum Failure: Error, Equatable, Sendable {
        case randomUnavailable
        case malformedEnvelope
        case cryptoFailure
    }

    /// The base64 envelope for `name` under `identityKeyPair`.
    public static func encrypt(_ name: String, identityKeyPair: IdentityKeyPair) throws(Failure) -> String {
        let nonce: Data
        do {
            nonce = try SecureRandom.bytes(nonceLength)
        } catch {
            throw .randomUnavailable
        }
        do {
            let cipher = try Aes256GcmSiv(key: key(for: identityKeyPair))
            let ciphertext = try cipher.encrypt(Data(name.utf8), nonce: nonce, associatedData: Data())
            return (Data([version]) + nonce + ciphertext).base64EncodedString()
        } catch {
            throw .cryptoFailure
        }
    }

    /// The name inside an envelope produced by `encrypt` under the same identity key pair.
    public static func decrypt(_ envelope: String, identityKeyPair: IdentityKeyPair) throws(Failure) -> String {
        guard let bytes = Data(base64Encoded: envelope), bytes.count > 1 + nonceLength, bytes.first == version else {
            throw .malformedEnvelope
        }
        let nonce = bytes.dropFirst().prefix(nonceLength)
        let ciphertext = bytes.dropFirst(1 + nonceLength)
        let plaintext: Data
        do {
            let cipher = try Aes256GcmSiv(key: key(for: identityKeyPair))
            plaintext = try cipher.decrypt(Data(ciphertext), nonce: Data(nonce), associatedData: Data())
        } catch {
            throw .cryptoFailure
        }
        guard let name = String(data: plaintext, encoding: .utf8) else { throw .malformedEnvelope }
        return name
    }

    private static func key(for identityKeyPair: IdentityKeyPair) throws -> Data {
        try hkdf(
            outputLength: 32,
            inputKeyMaterial: identityKeyPair.privateKey.serialize(),
            salt: Data(),
            info: info
        )
    }
}
