import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore

/// The linked-device history key exchange, v1 (MSGR-7.6-IOS; docs/history-transfer.md carries it and its vector for
/// MSGR-12.8-DESKTOP). After the phone's owner chose Transfer history (or Start fresh) for a device that just linked,
/// the phone seals ONE decision envelope to the same link-session public key the new device showed in its QR code and
/// relays it over the same `PUT /provisioning/{address}` route.
///
/// Construction — the provisioning envelope's (docs/provisioning.md), with its OWN HKDF info, so a key derived for one
/// can never open the other:
/// 1. a fresh ephemeral libsignal key pair; 2. `keyAgreement` with the new device's link-session public key;
/// 3. 32 bytes of HKDF-SHA256 over it, empty salt, info `msgr-history-transfer` (LibSignalClient `hkdf`);
/// 4. AES-256-GCM (CryptoKit), random 12-byte nonce, no AAD; the body is `ProvisioningEnvelopeBody`.
///
/// The v1 provisioning envelope itself is untouched: no archive key is ever added to it.
///
/// The plaintext binds the decision to the account, the new device and the link session; the new device refuses an
/// envelope whose binding is not its own (`open(_:with:expecting:)`). UTF-8 JSON in this exact key order, no
/// whitespace, `/` unescaped:
/// `{"v":1,"decision":"transfer","aci":"…","deviceId":2,"linkCode":"…","archiveId":"…","archiveKey":"<base64 32 B>",`
/// `"indexAttachmentId":"…","indexDigest":"<base64 32 B>","expiresAt":<ms>}`; a Start fresh decision stops after
/// `linkCode`. No recovery key, identity key or phone number is ever in it.
public enum HistoryTransferEnvelope {
    public static let version = HistoryTransferRules.version
    /// The HKDF info string (distinct from `ProvisioningEnvelope.info`).
    public static let info = Data("msgr-history-transfer".utf8)
    public static let keyLength = 32
    public static let digestLength = 32

    /// What the phone's owner chose. Exact wire spellings.
    public enum Decision: String, Equatable, Sendable {
        case transfer
        case startFresh
    }

    /// Whom and which link session a decision is for.
    public struct Binding: Equatable, Sendable {
        public let aci: String
        public let deviceId: Int
        public let linkCode: String

        public init(aci: String, deviceId: Int, linkCode: String) {
            self.aci = aci
            self.deviceId = deviceId
            self.linkCode = linkCode
        }
    }

    /// Where a transfer's archive is and the one-time key that opens it.
    public struct Archive: Equatable, Sendable {
        public let archiveId: String
        public let archiveKey: Data
        public let indexAttachmentId: String
        public let indexDigest: Data
        public let expiresAt: Int64

        public init(
            archiveId: String,
            archiveKey: Data,
            indexAttachmentId: String,
            indexDigest: Data,
            expiresAt: Int64
        ) {
            self.archiveId = archiveId
            self.archiveKey = archiveKey
            self.indexAttachmentId = indexAttachmentId
            self.indexDigest = indexDigest
            self.expiresAt = expiresAt
        }
    }

    /// The decision inside the ciphertext: `archive` is set exactly when the decision is `transfer`.
    public struct Plaintext: Equatable, Sendable {
        public let binding: Binding
        public let archive: Archive?

        /// A transfer of `archive`.
        public init(binding: Binding, archive: Archive) {
            self.binding = binding
            self.archive = archive
        }

        /// Start fresh: no archive, no key.
        public init(startFreshFor binding: Binding) {
            self.binding = binding
            archive = nil
        }

        public var decision: Decision {
            archive == nil ? .startFresh : .transfer
        }

        /// The contract's exact bytes.
        public func encoded() -> Data {
            var json = #"{"v":\#(HistoryTransferEnvelope.version),"decision":"# + Self.string(decision.rawValue)
            json += #","aci":"# + Self.string(binding.aci)
            json += #","deviceId":\#(binding.deviceId),"linkCode":"# + Self.string(binding.linkCode)
            if let archive {
                json += #","archiveId":"# + Self.string(archive.archiveId)
                json += #","archiveKey":"# + Self.string(archive.archiveKey.base64EncodedString())
                json += #","indexAttachmentId":"# + Self.string(archive.indexAttachmentId)
                json += #","indexDigest":"# + Self.string(archive.indexDigest.base64EncodedString())
                json += #","expiresAt":\#(archive.expiresAt)"#
            }
            return Data((json + "}").utf8)
        }

        /// Parses the contract's plaintext; nil for anything malformed (wrong version, unknown decision, a key or
        /// digest that is not 32 bytes, a transfer without its archive fields or a Start fresh carrying one).
        public static func decode(_ data: Data) -> Plaintext? {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (object["v"] as? NSNumber)?.intValue == HistoryTransferEnvelope.version,
                  let decision = (object["decision"] as? String).flatMap(Decision.init(rawValue:)),
                  let aci = object["aci"] as? String,
                  let deviceId = (object["deviceId"] as? NSNumber)?.intValue,
                  let linkCode = object["linkCode"] as? String
            else { return nil }
            let binding = Binding(aci: aci, deviceId: deviceId, linkCode: linkCode)
            let archiveFields = ["archiveId", "archiveKey", "indexAttachmentId", "indexDigest", "expiresAt"]
            switch decision {
            case .startFresh:
                guard archiveFields.allSatisfy({ object[$0] == nil }) else { return nil }
                return Plaintext(startFreshFor: binding)
            case .transfer:
                guard let archiveId = object["archiveId"] as? String,
                      let key = (object["archiveKey"] as? String).flatMap({ Data(base64Encoded: $0) }),
                      key.count == HistoryTransferRules.archiveKeyBytes,
                      let indexId = object["indexAttachmentId"] as? String,
                      let digest = (object["indexDigest"] as? String).flatMap({ Data(base64Encoded: $0) }),
                      digest.count == digestLength,
                      let expiresAt = (object["expiresAt"] as? NSNumber)?.int64Value
                else { return nil }
                return Plaintext(
                    binding: binding,
                    archive: Archive(
                        archiveId: archiveId,
                        archiveKey: key,
                        indexAttachmentId: indexId,
                        indexDigest: digest,
                        expiresAt: expiresAt
                    )
                )
            }
        }

        private static func string(_ value: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            guard let data = try? encoder.encode(value), let literal = String(bytes: data, encoding: .utf8) else {
                preconditionFailure("a JSON string literal failed to encode")
            }
            return literal
        }
    }

    /// HKDF-SHA256(agreement, salt: empty, info: `msgr-history-transfer`), 32 bytes.
    public static func derivedKey(agreement: Data) throws -> Data {
        try hkdf(outputLength: keyLength, inputKeyMaterial: agreement, salt: Data(), info: info)
    }

    /// Seals `plaintext` to the link-session public key `newDevicePublicKey` with `ephemeral` and `nonce` injected
    /// (the contract vector); production uses `seal(_:to:)`.
    public static func seal(
        _ plaintext: Data,
        to newDevicePublicKey: Data,
        ephemeral: PrivateKey,
        nonce: Data
    ) throws(ProvisioningEnvelope.SealFailure) -> ProvisioningEnvelopeBody {
        guard nonce.count == ProvisioningEnvelope.nonceLength, let gcmNonce = try? AES.GCM.Nonce(data: nonce) else {
            throw .invalidNonce
        }
        guard newDevicePublicKey.count == LinkingQRPayload.publicKeyLength,
              let theirs = try? PublicKey(newDevicePublicKey),
              let key = try? derivedKey(agreement: ephemeral.keyAgreement(with: theirs)),
              let sealed = try? AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: gcmNonce)
        else { throw .invalidPublicKey }
        return ProvisioningEnvelopeBody(
            ephemeralPublicKey: ephemeral.publicKey.serialize(),
            nonce: nonce,
            ciphertext: sealed.ciphertext + sealed.tag
        )
    }

    /// Seals with a fresh ephemeral key and a random nonce.
    public static func seal(
        _ plaintext: Data,
        to newDevicePublicKey: Data
    ) throws(ProvisioningEnvelope.SealFailure) -> ProvisioningEnvelopeBody {
        try seal(plaintext, to: newDevicePublicKey, ephemeral: .generate(), nonce: ProvisioningEnvelope.randomNonce())
    }

    /// What the new device does: opens `body` with its link-session private key and accepts the decision only when it
    /// parses and its binding is exactly `expected` (this account, this device id, this link code). Nil otherwise —
    /// a wrong key, a tampered body, another account / device / session, or a malformed plaintext.
    public static func open(
        _ body: ProvisioningEnvelopeBody,
        with newDevicePrivateKey: PrivateKey,
        expecting expected: Binding
    ) -> Plaintext? {
        let tagLength = ProvisioningEnvelope.tagLength
        guard body.ciphertext.count >= tagLength,
              let ephemeral = try? PublicKey(body.ephemeralPublicKey),
              let key = try? derivedKey(agreement: newDevicePrivateKey.keyAgreement(with: ephemeral)),
              let nonce = try? AES.GCM.Nonce(data: body.nonce),
              let box = try? AES.GCM.SealedBox(
                  nonce: nonce,
                  ciphertext: body.ciphertext.dropLast(tagLength),
                  tag: body.ciphertext.suffix(tagLength)
              ),
              let data = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
              let plaintext = Plaintext.decode(data),
              plaintext.binding == expected
        else { return nil }
        return plaintext
    }
}
