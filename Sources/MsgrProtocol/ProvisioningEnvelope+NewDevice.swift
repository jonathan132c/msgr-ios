import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore

// The NEW device's side of the device-linking contract (MSGR-32.2-IOS; docs/provisioning.md "New device"): the key
// pair whose public half the QR shows, the opener for the phone's envelope and the strict plaintext validator — the
// mirror of msgr-desktop's MSGR-12.6-DESKTOP link-codec.ts. Nothing here logs (SwiftLint no_logging_in_protocol); no
// failure carries a key, a code, an address or envelope bytes.

/// Why `ProvisioningEnvelope.decrypt` refused an envelope.
public enum ProvisioningOpenFailure: Error, Equatable, Sendable {
    /// The phone's ephemeral key is not 33 bytes or does not start with 0x05.
    case invalidEphemeralKey
    /// The agreement, the nonce or the AES-GCM tag failed: the envelope was not sealed for this key pair.
    case undecryptable
}

/// Why `NewDeviceProvisioner.receive` refused an envelope, in the order it checks. Nothing is delivered or stored for
/// any of them.
public enum NewDeviceRefusal: Error, Equatable, Sendable {
    /// No session waits at that address: never begun, or superseded by Show a new code (`renew`) or `discard`.
    case unknownAddress
    /// The session is older than `NewDeviceProvisioner.sessionLifetime` (the server's 10-minute address timeout).
    case expired
    /// The session already delivered one envelope: an address is good for exactly one link.
    case replayed
    case invalidEphemeralKey
    case undecryptable
    /// The plaintext opened but does not match the contract (`ProvisioningPlaintextValidator`).
    case invalidPlaintext
}

/// What the QR shows for one provisioning session: `msgr://link?address=<address>&key=<unpadded base64url key>`.
public struct ProvisioningCode: Equatable, Sendable {
    /// The provisioning socket's address (22 base64url characters).
    public let address: String
    /// The session's serialized public key: 0x05 followed by 32 bytes.
    public let publicKey: Data

    /// The QR's text, built by the same `LinkingQRPayload` the phone parses it with.
    public var qrText: String {
        LinkingQRPayload.text(address: address, publicKey: publicKey)
    }
}

/// A validated provisioning plaintext: everything the new device keeps from the phone. Not Codable, and its
/// description is redacted — the identity key pair is the account's private identity.
public struct ValidatedProvisioning: Equatable, Sendable, CustomStringConvertible {
    /// The account's aci, lowercased.
    public let aci: String
    /// `IdentityKeyPair.serialize()` bytes, proven to deserialize.
    public let identityKeyPair: Data
    /// The one-time code for `PUT /devices/link` (43 base64url characters).
    public let linkCode: String
    /// The account's 32-byte profile key, when the phone sent one.
    public let profileKey: Data?

    public var description: String {
        "ValidatedProvisioning(<redacted>)"
    }
}

/// The strict provisioning-plaintext validator (MSGR-7.2-ANDROID's `provisioning-plaintext` record; msgr-desktop
/// link-codec.ts `decodePlaintext`): a JSON object of at most 16 KiB whose keys are exactly `v`, `aci`,
/// `identityKeyPair` and `linkCode`, plus an optional `profileKey`; `v` is the number 1; `aci` is a UUID (compared
/// lowercased); `identityKeyPair` is canonical padded base64 that LibSignalClient deserializes as an `IdentityKeyPair`;
/// `linkCode` is 43 base64url characters (the server's `LINK_CODE_LENGTH`); `profileKey`, when present, is canonical
/// base64 of exactly 32 bytes and never null. Any other key — a device credential, a phone number — refuses the whole
/// plaintext.
public enum ProvisioningPlaintextValidator {
    /// The server's link-code length (32 random bytes, unpadded base64url).
    public static let linkCodeLength = 43
    static let required: Set<String> = ["v", "aci", "identityKeyPair", "linkCode"]
    static let optional: Set<String> = ["profileKey"]

    /// The validated plaintext, or nil when anything is off-contract.
    public static func validate(_ plaintext: Data) -> ValidatedProvisioning? {
        guard plaintext.count <= ProvisioningEnvelopeBody.maxEncodedSize,
              let object = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any]
        else { return nil }
        let keys = Set(object.keys)
        guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)),
              isVersion(object["v"]),
              let aci = (object["aci"] as? String)?.lowercased(), isAci(aci),
              let linkCode = object["linkCode"] as? String, isLinkCode(linkCode),
              let identity = canonicalBase64(object["identityKeyPair"]),
              (try? IdentityKeyPair(bytes: identity)) != nil
        else { return nil }
        var profileKey: Data?
        if keys.contains("profileKey") {
            guard let key = canonicalBase64(object["profileKey"]), key.count == ContentDocument.profileKeyLength else {
                return nil
            }
            profileKey = key
        }
        return ValidatedProvisioning(aci: aci, identityKeyPair: identity, linkCode: linkCode, profileKey: profileKey)
    }

    /// The number 1 (never `true`, a string or 1.5).
    private static func isVersion(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == Double(ProvisioningEnvelope.version)
    }

    private static func isAci(_ text: String) -> Bool {
        let groups = text.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        let hex = Set("0123456789abcdef".unicodeScalars)
        return groups.allSatisfy { group in group.unicodeScalars.allSatisfy(hex.contains) }
    }

    private static func isLinkCode(_ text: String) -> Bool {
        text.count == linkCodeLength && text.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A" ... "Z", "a" ... "z", "0" ... "9", "-", "_": true
            default: false
            }
        }
    }

    private static func canonicalBase64(_ value: Any?) -> Data? {
        guard let text = value as? String, !text.isEmpty, let data = Data(base64Encoded: text),
              data.base64EncodedString() == text
        else { return nil }
        return data
    }
}

/// The new device's provisioning sessions (MSGR-32.2-IOS): at most ONE current session — a LibSignalClient key pair
/// held in memory only, the server-given address and its start time on the injected clock.
///
/// Invariants:
/// - `begin` (and Show a new code's `renew`) replaces the session: the old key pair and address are discarded, so an
///   envelope for the old address is refused (`.unknownAddress`) and one sealed for the old key cannot open.
/// - `receive` refuses, in this order, with nothing returned: an unknown or superseded address, a session at or past
///   `sessionLifetime`, a session that already delivered, a bad ephemeral key, a failed decrypt, an off-contract
///   plaintext. On success the session is marked consumed and its private key dropped BEFORE the plaintext is
///   returned, so a replay can never open twice.
/// - The private key never leaves this object, is never serialized, stored or logged.
public final class NewDeviceProvisioner: @unchecked Sendable {
    /// How long a session accepts an envelope: the server's `PROVISIONING_TIMEOUT_MS` (10 minutes).
    public static let sessionLifetime: TimeInterval = 600

    private struct Session {
        let address: String
        let createdAt: Date
        var privateKey: PrivateKey?
        let publicKey: Data
        var consumed = false
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private let makeKey: @Sendable () -> PrivateKey
    private var session: Session?

    /// `now` is the session clock (injected by tests).
    public convenience init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(now: now, makeKey: { PrivateKey.generate() })
    }

    /// Tests inject the key pair (the contract vector's 32 × 0x11).
    init(now: @escaping @Sendable () -> Date, makeKey: @escaping @Sendable () -> PrivateKey) {
        self.now = now
        self.makeKey = makeKey
    }

    /// Starts a session for the socket's `address` with a fresh key pair, discarding any previous one.
    @discardableResult
    public func begin(address: String) -> ProvisioningCode {
        let key = makeKey()
        let publicKey = key.publicKey.serialize()
        lock.withLock {
            session = Session(address: address, createdAt: now(), privateKey: key, publicKey: publicKey)
        }
        return ProvisioningCode(address: address, publicKey: publicKey)
    }

    /// Show a new code: the old key pair and address are discarded and a new session starts at `address`.
    @discardableResult
    public func renew(address: String) -> ProvisioningCode {
        discard()
        return begin(address: address)
    }

    /// Discards the current session (its key pair and address) without starting another.
    public func discard() {
        lock.withLock { session = nil }
    }

    /// Opens and validates the envelope that arrived at `address` (see the type's invariants for the refusal order).
    public func receive(
        _ body: ProvisioningEnvelopeBody,
        at address: String
    ) throws(NewDeviceRefusal) -> ValidatedProvisioning {
        lock.lock()
        defer { lock.unlock() }
        guard var current = session, current.address == address else { throw .unknownAddress }
        guard now().timeIntervalSince(current.createdAt) < Self.sessionLifetime else { throw .expired }
        guard !current.consumed, let key = current.privateKey else { throw .replayed }
        let plaintext: Data
        do {
            plaintext = try ProvisioningEnvelope.decrypt(body, with: key)
        } catch .invalidEphemeralKey {
            throw .invalidEphemeralKey
        } catch {
            throw .undecryptable
        }
        guard let validated = ProvisioningPlaintextValidator.validate(plaintext) else { throw .invalidPlaintext }
        current.consumed = true
        current.privateKey = nil
        session = current
        return validated
    }
}
