import Foundation

// JSON bodies for every row of the P0 wire contract (`/v1`). Field names are the wire names verbatim;
// timestamps are millisecond-epoch `Int64` (never `Date`, so no rounding), binary values are base64 `Data`.

/// The coders every `MsgrClient` request and response goes through, configured once so no call site can
/// drift: base64 `Data`, integer timestamps passed through untouched, absent optionals omitted (not `null`).
public enum MsgrWire {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dataEncodingStrategy = .base64
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        return decoder
    }
}

/// An empty JSON object, for routes that return 200 with no meaningful body or take none.
public struct EmptyBody: Codable, Equatable, Sendable {
    public init() {}
}

// MARK: - Registration

/// `POST /registration/session` request: the E.164 number to register.
public struct RegistrationSessionRequest: Codable, Equatable, Sendable {
    public let number: String

    public init(number: String) {
        self.number = number
    }
}

/// `POST /registration/session` response: the session and the earliest time (ms epoch) a code may be sent.
public struct RegistrationSession: Codable, Equatable, Sendable {
    public let sessionId: String
    public let nextCodeAt: Int64

    public init(sessionId: String, nextCodeAt: Int64) {
        self.sessionId = sessionId
        self.nextCodeAt = nextCodeAt
    }
}

/// `POST /registration/session/{id}/code` request; `transport` is `"sms"` in P0.
public struct VerificationCodeRequest: Codable, Equatable, Sendable {
    public let transport: String

    public init(transport: String = "sms") {
        self.transport = transport
    }
}

/// `PUT /registration/session/{id}/verify` request: the code the user typed.
public struct VerifyCodeRequest: Codable, Equatable, Sendable {
    public let code: String

    public init(code: String) {
        self.code = code
    }
}

/// `PUT /registration/session/{id}/verify` response.
public struct VerifyCodeResponse: Codable, Equatable, Sendable {
    public let verified: Bool

    public init(verified: Bool) {
        self.verified = verified
    }
}

/// `POST /registration` request. `registrationLock` is omitted from the JSON when nil.
public struct RegistrationRequest: Codable, Equatable, Sendable {
    /// The new device's name and the password it will authenticate with.
    public struct Device: Codable, Equatable, Sendable {
        public let name: String
        public let password: String

        public init(name: String, password: String) {
            self.name = name
            self.password = password
        }
    }

    /// The registration-lock PIN, sent only when re-registering a locked number.
    public struct RegistrationLock: Codable, Equatable, Sendable {
        public let pin: String

        public init(pin: String) {
            self.pin = pin
        }
    }

    public let sessionId: String
    public let identityKey: Data
    public let registrationId: Int
    public let device: Device
    public let registrationLock: RegistrationLock?

    public init(
        sessionId: String,
        identityKey: Data,
        registrationId: Int,
        device: Device,
        registrationLock: RegistrationLock? = nil
    ) {
        self.sessionId = sessionId
        self.identityKey = identityKey
        self.registrationId = registrationId
        self.device = device
        self.registrationLock = registrationLock
    }
}

/// `POST /registration` response: the identifiers that, with the device password, form a `DeviceCredential`.
public struct RegistrationResponse: Codable, Equatable, Sendable {
    public let aci: String
    public let deviceId: Int

    public init(aci: String, deviceId: Int) {
        self.aci = aci
        self.deviceId = deviceId
    }
}

// MARK: - Keys

/// A one-time EC prekey: libsignal's serialized 33-byte public key (type byte included).
public struct PreKey: Codable, Equatable, Sendable {
    public let keyId: Int
    public let publicKey: Data

    public init(keyId: Int, publicKey: Data) {
        self.keyId = keyId
        self.publicKey = publicKey
    }
}

/// A signed prekey (EC signed prekey, Kyber last-resort or Kyber one-time): the public key plus the identity
/// key's signature over it. The server never verifies signatures; clients do.
///
/// On the wire an EC `publicKey` is libsignal's 33-byte serialized key and its signature is over those 33 bytes. A
/// Kyber `publicKey` is the raw 1568-byte ML-KEM-1024 key: libsignal's 1569-byte `KEMPublicKey.serialize()` with its
/// leading 0x08 type byte removed. A Kyber signature is over the 1569-byte form (0x08 || publicKey), never over the
/// wire bytes, so a reader prepends 0x08 before building the `KEMPublicKey` or verifying.
public struct SignedPreKey: Codable, Equatable, Sendable {
    public let keyId: Int
    public let publicKey: Data
    public let signature: Data

    public init(keyId: Int, publicKey: Data, signature: Data) {
        self.keyId = keyId
        self.publicKey = publicKey
        self.signature = signature
    }
}

/// `PUT /keys` request: the device's prekey upload. `identityKey` is the 33-byte serialized identity public key (the
/// server refuses a different one with 409 `IDENTITY_KEY_MISMATCH`); the signed and last-resort keys replace the
/// stored ones; the one-time arrays are added to the pools (each capped at 100, else 409 `PREKEY_POOL_FULL`) and may
/// be empty. Key encodings: see `SignedPreKey`.
public struct PreKeyUpload: Codable, Equatable, Sendable {
    public let identityKey: Data
    public let signedPreKey: SignedPreKey
    public let pqLastResortPreKey: SignedPreKey
    public let oneTimePreKeys: [PreKey]
    public let pqOneTimePreKeys: [SignedPreKey]

    public init(
        identityKey: Data,
        signedPreKey: SignedPreKey,
        pqLastResortPreKey: SignedPreKey,
        oneTimePreKeys: [PreKey],
        pqOneTimePreKeys: [SignedPreKey]
    ) {
        self.identityKey = identityKey
        self.signedPreKey = signedPreKey
        self.pqLastResortPreKey = pqLastResortPreKey
        self.oneTimePreKeys = oneTimePreKeys
        self.pqOneTimePreKeys = pqOneTimePreKeys
    }
}

/// `GET /keys/count` response: how many unused one-time EC and Kyber prekeys the server still holds.
public struct PreKeyCount: Codable, Equatable, Sendable {
    public let oneTime: Int
    public let pqOneTime: Int

    public init(oneTime: Int, pqOneTime: Int) {
        self.oneTime = oneTime
        self.pqOneTime = pqOneTime
    }
}

/// `GET /keys/{aci}/{deviceId or *}` response: what a sender needs to start a session with each device.
public struct PreKeyBundle: Codable, Equatable, Sendable {
    /// One device's keys; `preKey` is absent once the device's one-time EC prekeys run out.
    public struct Device: Codable, Equatable, Sendable {
        public let deviceId: Int
        public let registrationId: Int
        public let signedPreKey: SignedPreKey
        public let preKey: PreKey?
        public let pqPreKey: SignedPreKey

        public init(
            deviceId: Int,
            registrationId: Int,
            signedPreKey: SignedPreKey,
            preKey: PreKey?,
            pqPreKey: SignedPreKey
        ) {
            self.deviceId = deviceId
            self.registrationId = registrationId
            self.signedPreKey = signedPreKey
            self.preKey = preKey
            self.pqPreKey = pqPreKey
        }
    }

    public let identityKey: Data
    public let devices: [Device]

    public init(identityKey: Data, devices: [Device]) {
        self.identityKey = identityKey
        self.devices = devices
    }
}

// MARK: - Messages

/// `PUT /messages/{aci}` request: one ciphertext per destination device, all sharing one timestamp.
public struct OutgoingMessageBatch: Codable, Equatable, Sendable {
    /// One device's ciphertext; `type` is an envelope type value (`prekey`, `ciphertext`, ...).
    public struct Message: Codable, Equatable, Sendable {
        public let destinationDeviceId: Int
        public let destinationRegistrationId: Int
        public let type: String
        public let content: Data

        public init(destinationDeviceId: Int, destinationRegistrationId: Int, type: String, content: Data) {
            self.destinationDeviceId = destinationDeviceId
            self.destinationRegistrationId = destinationRegistrationId
            self.type = type
            self.content = content
        }
    }

    public let timestamp: Int64
    public let messages: [Message]

    public init(timestamp: Int64, messages: [Message]) {
        self.timestamp = timestamp
        self.messages = messages
    }
}

/// 409 body on `PUT /messages/{aci}`: devices the batch missed and devices it named that no longer exist.
public struct MismatchedDevices: Codable, Equatable, Sendable {
    public let missingDevices: [Int]
    public let extraDevices: [Int]

    public init(missingDevices: [Int], extraDevices: [Int]) {
        self.missingDevices = missingDevices
        self.extraDevices = extraDevices
    }
}

/// 410 body on `PUT /messages/{aci}`: devices whose registration id changed; their sessions are stale.
public struct StaleDevices: Codable, Equatable, Sendable {
    public let staleDevices: [Int]

    public init(staleDevices: [Int]) {
        self.staleDevices = staleDevices
    }
}

/// One pending envelope, from `GET /messages` or a websocket frame. `content` is ciphertext; the server
/// cannot read it. `type` is one of `prekey`, `ciphertext`, `receipt`, `typing`, `sync`, `call`.
public struct IncomingEnvelope: Codable, Equatable, Sendable {
    public let guid: String
    public let type: String
    public let sourceAci: String
    public let sourceDeviceId: Int
    public let timestamp: Int64
    public let content: Data

    public init(guid: String, type: String, sourceAci: String, sourceDeviceId: Int, timestamp: Int64, content: Data) {
        self.guid = guid
        self.type = type
        self.sourceAci = sourceAci
        self.sourceDeviceId = sourceDeviceId
        self.timestamp = timestamp
        self.content = content
    }
}

/// The frame the client sends on the live-delivery websocket once an envelope's processing has committed:
/// `{"ack": "<guid>"}`. The server drops the envelope only on this ack; an unacked envelope is redelivered.
public struct SocketAck: Codable, Equatable, Sendable {
    public let ack: String

    public init(ack: String) {
        self.ack = ack
    }
}

/// `GET /messages` response: up to 100 envelopes oldest-first, and whether more are queued.
public struct IncomingEnvelopeList: Codable, Equatable, Sendable {
    public let messages: [IncomingEnvelope]
    public let more: Bool

    public init(messages: [IncomingEnvelope], more: Bool) {
        self.messages = messages
        self.more = more
    }
}

// MARK: - Accounts

/// `PUT /accounts/push` request; `platform` is `"apns"` on iOS.
public struct PushTokenRequest: Codable, Equatable, Sendable {
    public let platform: String
    public let token: String

    public init(platform: String = "apns", token: String) {
        self.platform = platform
        self.token = token
    }
}

/// `PUT /accounts/username/reserve` request: the case-folded nickname without its discriminator.
public struct UsernameReserveRequest: Codable, Equatable, Sendable {
    public let nickname: String

    public init(nickname: String) {
        self.nickname = nickname
    }
}

/// `PUT /accounts/username/reserve` response: the full `nickname.NN` and the token that confirms it.
public struct UsernameReserveResponse: Codable, Equatable, Sendable {
    public let username: String
    public let reservationToken: String

    public init(username: String, reservationToken: String) {
        self.username = username
        self.reservationToken = reservationToken
    }
}

/// `PUT /accounts/username/confirm` request.
public struct UsernameConfirmRequest: Codable, Equatable, Sendable {
    public let reservationToken: String

    public init(reservationToken: String) {
        self.reservationToken = reservationToken
    }
}

/// `GET /accounts/username/{usernameHash}` response: the account the username points at.
public struct UsernameLookupResponse: Codable, Equatable, Sendable {
    public let aci: String

    public init(aci: String) {
        self.aci = aci
    }
}

/// The server's error body, `{"error":{"code","message","requestId"}}`: `code` is the stable machine-readable reason
/// (for example `IDENTITY_KEY_MISMATCH` or `PREKEY_POOL_FULL`, which share status 409 on `PUT /keys`).
public struct ServerErrorEnvelope: Decodable, Equatable, Sendable {
    /// The `error` object.
    public struct Detail: Decodable, Equatable, Sendable {
        public let code: String
        public let message: String?
        public let requestId: String?
    }

    public let error: Detail
}

/// 423 body: how long the registration lock still holds.
struct LockedBody: Decodable {
    let timeRemaining: Int64
}

/// 429 body: the server's requested back-off in seconds.
struct RateLimitedBody: Decodable {
    let retryAfter: Int64
}
