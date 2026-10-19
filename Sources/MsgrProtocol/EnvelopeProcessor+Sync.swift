import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

/// The own-device `sync` envelope's ciphertext check (MSGR-7.3-IOS), kept apart from `EnvelopeProcessor.swift` for its
/// file length limit (moved by MSGR-8.3-IOS, unchanged).
extension EnvelopeProcessor {
    /// For a `sync` envelope (MSGR-7.3-IOS): which ciphertext it carries, and this device's identity key, which the
    /// sender's must equal (see `process`). A PreKeySignalMessage under any other key is refused here, before
    /// decrypting, so no prekey is consumed and no identity row is written for that key.
    func syncCiphertext(
        _ envelope: IncomingEnvelope,
        context: StoreContext
    ) throws -> (type: String, ownIdentity: Data) {
        let ownIdentity = try store.identityKeyPair(context: context).identityKey.serialize()
        guard let message = try? PreKeySignalMessage(bytes: envelope.content) else {
            return ("ciphertext", ownIdentity)
        }
        guard message.identityKey.serialize() == ownIdentity else {
            throw EnvelopeFailure.decryptionFailed
        }
        return ("prekey", ownIdentity)
    }
}
