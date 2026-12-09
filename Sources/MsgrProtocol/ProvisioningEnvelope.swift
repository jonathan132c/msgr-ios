import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
import MsgrStorage

/// The device-linking provisioning envelope (MSGR-7.3-IOS; the contract shared with MSGR-7.2-ANDROID and opened by
/// the desktop / tablet client, MSGR-10.1-XREPO — docs/provisioning.md carries it and its test vector).
///
/// Construction, exactly:
/// 1. a fresh ephemeral libsignal key pair (LibSignalClient `PrivateKey.generate()`);
/// 2. the X25519 agreement of its private key with the scanned new-device public key (`keyAgreement`);
/// 3. 32 bytes of HKDF-SHA256 over that agreement, empty salt, info `msgr-provisioning` (LibSignalClient `hkdf`);
/// 4. AES-256-GCM (CryptoKit) over the plaintext with a random 12-byte nonce and no associated data.
///
/// The plaintext is UTF-8 JSON in this exact key order, no whitespace, `/` unescaped:
/// `{"v":1,"aci":"…","identityKeyPair":"<base64 of IdentityKeyPair.serialize()>","linkCode":"…"}`, with
/// `"profileKey":"<base64 of 32 bytes>"` appended only when the phone has one (the MSGR-2.9-IOS `local_profile` key;
/// anything but 32 bytes is omitted). Never the phone number.
///
/// Every primitive comes from LibSignalClient or CryptoKit (no hand-rolled cryptography). Nothing here logs; the
/// identity key pair exists only in the sealed plaintext, which is dropped once sealed.
public enum ProvisioningEnvelope {
    /// The contract's version field.
    public static let version = 1
    /// The HKDF info string.
    public static let info = Data("msgr-provisioning".utf8)
    /// Bytes of derived key, nonce and tag.
    public static let keyLength = 32
    public static let nonceLength = 12
    public static let tagLength = 16

    /// What the new device receives inside the ciphertext.
    public struct Plaintext: Equatable, Sendable {
        public let aci: String
        public let identityKeyPair: Data
        public let linkCode: String
        public let profileKey: Data?

        public init(aci: String, identityKeyPair: Data, linkCode: String, profileKey: Data? = nil) {
            self.aci = aci
            self.identityKeyPair = identityKeyPair
            self.linkCode = linkCode
            self.profileKey = profileKey
        }

        /// The contract's exact bytes: keys in the order v, aci, identityKeyPair, linkCode, profileKey (when present).
        public func encoded() -> Data {
            var json = #"{"v":\#(ProvisioningEnvelope.version),"aci":"# + Self.string(aci)
            json += #","identityKeyPair":"# + Self.string(identityKeyPair.base64EncodedString())
            json += #","linkCode":"# + Self.string(linkCode)
            if let profileKey, profileKey.count == ContentDocument.profileKeyLength {
                json += #","profileKey":"# + Self.string(profileKey.base64EncodedString())
            }
            return Data((json + "}").utf8)
        }

        /// One JSON string literal, escaped as JSON requires (and `/` left alone).
        private static func string(_ value: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            guard let data = try? encoder.encode(value), let literal = String(bytes: data, encoding: .utf8) else {
                preconditionFailure("a JSON string literal failed to encode")
            }
            return literal
        }
    }

    /// Why sealing failed: the scanned key is not a usable libsignal public key, or the nonce is not 12 bytes.
    public enum SealFailure: Error, Equatable, Sendable {
        case invalidPublicKey
        case invalidNonce
    }

    /// The symmetric key both sides derive: HKDF-SHA256(agreement, salt: empty, info: `msgr-provisioning`), 32 bytes.
    public static func derivedKey(agreement: Data) throws -> Data {
        try hkdf(outputLength: keyLength, inputKeyMaterial: agreement, salt: Data(), info: info)
    }

    /// Seals `plaintext` for the new device whose serialized public key is `newDevicePublicKey`, with `ephemeral` as
    /// the phone's key and `nonce` as the AES-GCM nonce. Production passes a fresh key and random nonce
    /// (`seal(_:to:)`); the contract vector injects both.
    public static func seal(
        _ plaintext: Data,
        to newDevicePublicKey: Data,
        ephemeral: PrivateKey,
        nonce: Data
    ) throws(SealFailure) -> ProvisioningEnvelopeBody {
        guard nonce.count == nonceLength, let gcmNonce = try? AES.GCM.Nonce(data: nonce) else {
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
    ) throws(SealFailure) -> ProvisioningEnvelopeBody {
        try seal(plaintext, to: newDevicePublicKey, ephemeral: .generate(), nonce: randomNonce())
    }

    /// Opens `body` with the new device's private key. Nil when it does not open (`decrypt` says why).
    public static func open(_ body: ProvisioningEnvelopeBody, with newDevicePrivateKey: PrivateKey) -> Data? {
        try? decrypt(body, with: newDevicePrivateKey)
    }

    /// The new device's opener (MSGR-32.2-IOS): the exact inverse of `seal`. The phone's ephemeral key must be
    /// libsignal's 33-byte serialized Curve25519 key (type byte 0x05), checked BEFORE it is parsed
    /// (`.invalidEphemeralKey`); a key the agreement cannot use, a wrong nonce, a short ciphertext or a failed GCM tag
    /// is `.undecryptable`. Every primitive is LibSignalClient's (agreement, HKDF) or CryptoKit's (AES-256-GCM).
    public static func decrypt(
        _ body: ProvisioningEnvelopeBody,
        with newDevicePrivateKey: PrivateKey
    ) throws(ProvisioningOpenFailure) -> Data {
        guard body.ephemeralPublicKey.count == LinkingQRPayload.publicKeyLength,
              body.ephemeralPublicKey.first == LinkingQRPayload.publicKeyType
        else { throw .invalidEphemeralKey }
        guard body.ciphertext.count >= tagLength,
              let ephemeral = try? PublicKey(body.ephemeralPublicKey),
              let key = try? derivedKey(agreement: newDevicePrivateKey.keyAgreement(with: ephemeral)),
              let nonce = try? AES.GCM.Nonce(data: body.nonce),
              let box = try? AES.GCM.SealedBox(
                  nonce: nonce,
                  ciphertext: body.ciphertext.dropLast(tagLength),
                  tag: body.ciphertext.suffix(tagLength)
              ),
              let plaintext = try? AES.GCM.open(box, using: SymmetricKey(data: key))
        else { throw .undecryptable }
        return plaintext
    }

    static func randomNonce() -> Data {
        Data(AES.GCM.Nonce())
    }
}

/// One completed link (MSGR-7.6-IOS): the account, the one-time link code the new device registered with, and the
/// scanned link-session address and public key. A history decision (`HistoryTransferEnvelope`) is bound to it and
/// sealed for its key. Held in memory only, by the shell, until the phone's owner decided.
public struct LinkSession: Equatable, Sendable {
    public let aci: String
    public let linkCode: String
    public let address: String
    public let publicKey: Data

    public init(aci: String, linkCode: String, address: String, publicKey: Data) {
        self.aci = aci
        self.linkCode = linkCode
        self.address = address
        self.publicKey = publicKey
    }
}

/// Why linking a new device did not complete. Payload-free: no case carries a key, a code or an address.
public enum DeviceLinkFailure: Error, Equatable, Sendable {
    /// The account already has the maximum of 5 devices (a 409 on `POST /devices/link-code`).
    case deviceLimitReached
    /// The scanned key could not be used to seal the envelope.
    case invalidCode
    /// This device's identity key pair could not be read from the Keychain (locked, missing).
    case identityUnavailable
    /// No socket waits at the scanned address any more (404): the new device closed or timed out.
    case newDeviceGone
    /// The client carries no device credential.
    case missingCredential
    /// Any other failed request.
    case network
}

/// The phone's side of linking (MSGR-7.3-IOS): `POST /devices/link-code` → build the contract's plaintext → seal it
/// for the scanned key → `PUT /provisioning/{address}`.
///
/// The identity private key is read from the Keychain (through `MsgrSignalProtocolStore.identityKeyPair`) for this
/// one call only, serialized into the plaintext and sealed; it is never written anywhere else, never logged, and the
/// plaintext is not kept after sealing.
public struct DeviceLinker: Sendable {
    let client: MsgrClient
    let identityKeyPair: @Sendable () throws -> Data
    let profileKey: @Sendable () -> Data?
    /// Seals (plaintext, new-device public key).
    let seal: @Sendable (Data, Data) throws -> ProvisioningEnvelopeBody

    /// `client` carries this (primary) device's credential, whose aci goes into the plaintext; `store` is the
    /// Keychain-backed protocol store the identity key pair is read from; `profiles` holds the account's profile key
    /// (MSGR-2.9-IOS), shared with the new device when there is one (an unreadable one is omitted, never fatal).
    public init(client: MsgrClient, store: MsgrSignalProtocolStore, profiles: ProfileStore? = nil) {
        self.init(
            client: client,
            identityKeyPair: { try store.identityKeyPair(context: NullContext()).serialize() },
            profileKey: { try? profiles?.localProfileKey() }
        )
    }

    /// Tests inject the identity read and the seal (the contract vector pins a fixed ephemeral key and nonce).
    init(
        client: MsgrClient,
        identityKeyPair: @escaping @Sendable () throws -> Data,
        profileKey: @escaping @Sendable () -> Data? = { nil },
        seal: @escaping @Sendable (Data, Data) throws -> ProvisioningEnvelopeBody = { plaintext, key in
            try ProvisioningEnvelope.seal(plaintext, to: key)
        }
    ) {
        self.client = client
        self.identityKeyPair = identityKeyPair
        self.profileKey = profileKey
        self.seal = seal
    }

    /// Links the new device that showed `payload`: mints a link code, seals the plaintext for its key and relays it.
    /// Returns the link session (MSGR-7.6-IOS): what a later history decision is bound to and sealed for.
    @discardableResult
    public func link(_ payload: LinkingQRPayload) async throws(DeviceLinkFailure) -> LinkSession {
        guard let aci = client.credential?.aci.lowercased() else { throw .missingCredential }
        let linkCode: String
        do throws(MsgrAPIError) {
            linkCode = try await client.createLinkCode().linkCode
        } catch .http(status: 409, body: _) {
            throw .deviceLimitReached
        } catch {
            throw Self.failure(error)
        }
        let body: ProvisioningEnvelopeBody
        do {
            let identity: Data
            do {
                identity = try identityKeyPair()
            } catch {
                throw DeviceLinkFailure.identityUnavailable
            }
            let plaintext = ProvisioningEnvelope.Plaintext(
                aci: aci,
                identityKeyPair: identity,
                linkCode: linkCode,
                profileKey: profileKey()
            )
            body = try seal(plaintext.encoded(), payload.publicKey)
        } catch let failure as DeviceLinkFailure {
            throw failure
        } catch {
            throw .invalidCode
        }
        do throws(MsgrAPIError) {
            try await client.sendProvisioningEnvelope(body, to: payload.address)
        } catch .http(status: 404, body: _) {
            throw .newDeviceGone
        } catch {
            throw Self.failure(error)
        }
        return LinkSession(aci: aci, linkCode: linkCode, address: payload.address, publicKey: payload.publicKey)
    }

    private static func failure(_ error: MsgrAPIError) -> DeviceLinkFailure {
        switch error {
        case .missingCredential: .missingCredential
        default: .network
        }
    }
}
