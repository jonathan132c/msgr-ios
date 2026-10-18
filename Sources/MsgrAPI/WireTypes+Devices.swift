import Foundation

// The linked-device and provisioning bodies of MSGR-7.1-SERVER (MSGR-7.3-IOS). Field names are the wire names
// verbatim; timestamps are ms-epoch `Int64`; binary values are base64 `Data` through `MsgrWire`'s coders.

/// One device of the account in `GET /devices` (primary only). `created` and `lastSeen` are ms-epoch; `name` is the
/// bytes the device sent as its name, read back as UTF-8 (nil when it sent none).
public struct LinkedDevice: Codable, Equatable, Sendable {
    public let deviceId: Int
    public let name: String?
    public let created: Int64
    public let lastSeen: Int64

    public init(deviceId: Int, name: String?, created: Int64, lastSeen: Int64) {
        self.deviceId = deviceId
        self.name = name
        self.created = created
        self.lastSeen = lastSeen
    }
}

/// `GET /devices` response: every device of the account, the primary (device 1) included.
public struct LinkedDeviceList: Codable, Equatable, Sendable {
    public let devices: [LinkedDevice]

    public init(devices: [LinkedDevice]) {
        self.devices = devices
    }
}

/// `POST /devices/link-code` response: the one-time code (10 minutes) the new device spends on `PUT /devices/link`.
/// It travels to the new device only inside the provisioning envelope's ciphertext.
public struct LinkCodeResponse: Codable, Equatable, Sendable {
    public let linkCode: String

    public init(linkCode: String) {
        self.linkCode = linkCode
    }
}

/// `PUT /provisioning/{address}` request (the device-linking contract, docs/provisioning.md): the phone's ephemeral
/// 33-byte public key, the 12-byte AES-GCM nonce and the ciphertext followed by its 16-byte tag, each standard base64.
/// The whole body is at most `maxEncodedSize` bytes; the server checks the shape only and cannot open it.
public struct ProvisioningEnvelopeBody: Codable, Equatable, Sendable {
    /// The contract's (and the server's `bodyLimit`) ceiling for the encoded body: 16 KiB.
    public static let maxEncodedSize = 16 * 1024

    public let ephemeralPublicKey: Data
    public let nonce: Data
    public let ciphertext: Data

    public init(ephemeralPublicKey: Data, nonce: Data, ciphertext: Data) {
        self.ephemeralPublicKey = ephemeralPublicKey
        self.nonce = nonce
        self.ciphertext = ciphertext
    }
}
