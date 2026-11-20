import Foundation
import LibSignalClient
import MsgrAPI
import MsgrStorage

// MARK: - Decryption

/// The envelope's LibSignalClient decryption, kept apart from `EnvelopeProcessor.swift` for its file length limit
/// (moved by MSGR-4.21-IOS, unchanged).
extension EnvelopeProcessor {
    func decrypt(
        _ envelope: IncomingEnvelope,
        from source: ProtocolAddress,
        to local: ProtocolAddress,
        context: StoreContext
    ) throws(EnvelopeFailure) -> Data {
        do {
            var type = envelope.type
            // Only an own-device sync is bound to this device's identity key; nil for any other type.
            var ownIdentity: Data?
            if type == Self.syncType {
                let sync = try syncCiphertext(envelope, context: context)
                type = sync.type
                ownIdentity = sync.ownIdentity
            } else if [CallEnvelope.type, TypingEnvelope.type, Self.storyType].contains(type) {
                // MSGR-8.3-IOS `call` / MSGR-4.22-IOS `typing`: like `sync`, the type does not say which ciphertext
                // it carries. This only picks the ciphertext form; `decryptedContent` applies nothing but a typing
                // document from a `typing` envelope (MSGR-11.87-IOS), after the ratchet advanced here.
                type = (try? PreKeySignalMessage(bytes: envelope.content)) == nil ? "ciphertext" : "prekey"
            }
            let plaintext: Data
            switch type {
            case "prekey":
                plaintext = try signalDecryptPreKey(
                    message: PreKeySignalMessage(bytes: envelope.content),
                    from: source,
                    localAddress: local,
                    sessionStore: store,
                    identityStore: store,
                    preKeyStore: store,
                    signedPreKeyStore: store,
                    kyberPreKeyStore: store,
                    context: context
                )
            case "ciphertext":
                plaintext = try signalDecrypt(
                    message: SignalMessage(bytes: envelope.content),
                    from: source,
                    to: local,
                    sessionStore: store,
                    identityStore: store,
                    context: context
                )
            default:
                throw EnvelopeFailure.unsupportedEnvelopeType
            }
            // A SignalMessage carries no identity key: the session's stored one must be this device's too. Throwing
            // here, inside the envelope's transaction, rolls the ratchet advance back.
            if let ownIdentity, try store.identity(for: source, context: context)?.serialize() != ownIdentity {
                throw EnvelopeFailure.decryptionFailed
            }
            return plaintext
        } catch let failure as EnvelopeFailure {
            throw failure
        } catch is SignalError {
            // LibSignalClient refused the ciphertext itself (bad MAC, unknown prekey, replayed counter): poison.
            throw .decryptionFailed
        } catch {
            // LibSignalClient rethrows a store callback's own error unchanged, so anything that is not a SignalError
            // came from the stores (a Keychain read while the device is locked, a database failure). That is
            // transient: the envelope must stay unrecorded and unacked so it still decrypts once the store recovers.
            throw .storage
        }
    }
}
