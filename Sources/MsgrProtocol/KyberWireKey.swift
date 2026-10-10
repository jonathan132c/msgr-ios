import Foundation
import LibSignalClient

/// The Kyber public-key wire encoding shared with msgr-server and the Android client.
///
/// libsignal's `KEMPublicKey.serialize()` is 1569 bytes: the type byte 0x08 followed by the raw 1568-byte
/// ML-KEM-1024 public key. The wire carries only the raw 1568 bytes; the identity key's signature is always over the
/// 1569-byte serialized form (0x08 || key), never over the wire bytes, so a reader prepends 0x08 again before
/// building a `KEMPublicKey` or verifying the signature.
public enum KyberWireKey {
    /// libsignal's Kyber-1024 key-type byte.
    public static let typeByte: UInt8 = 0x08
    /// The raw ML-KEM-1024 public key length: what the wire carries.
    public static let wireLength = 1568

    /// The wire bytes of `key`. Fails loudly with `.unexpectedKeyEncoding` unless the serialization is exactly
    /// 0x08 followed by 1568 bytes — it never truncates a different encoding silently.
    public static func wireBytes(_ key: KEMPublicKey) throws(PreKeyFailure) -> Data {
        let serialized = key.serialize()
        guard serialized.count == wireLength + 1, serialized.first == typeByte else {
            throw .unexpectedKeyEncoding
        }
        return Data(serialized.dropFirst())
    }

    /// The 1569-byte serialized form (0x08 || `wire`) a signature covers.
    public static func signedBytes(fromWire wire: Data) -> Data {
        Data([typeByte]) + wire
    }

    /// The `KEMPublicKey` a wire key (`wireLength` bytes) stands for.
    public static func kemPublicKey(fromWire wire: Data) throws(PreKeyFailure) -> KEMPublicKey {
        guard wire.count == wireLength else { throw .unexpectedKeyEncoding }
        do {
            return try KEMPublicKey(signedBytes(fromWire: wire))
        } catch {
            throw .unexpectedKeyEncoding
        }
    }
}
