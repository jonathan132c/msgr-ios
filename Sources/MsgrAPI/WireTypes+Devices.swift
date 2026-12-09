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

/// `PUT /devices/link` request (MSGR-32.2-IOS, the new device's side of MSGR-7.1-SERVER): the one-time link code the
/// phone sealed into the provisioning envelope, this device's registration id and its own name / password. Field names
/// mirror `POST /registration` and the server's `LinkBody` exactly. `description` is redacted: the code and the
/// password are secrets.
public struct LinkDeviceRequest: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// This device's name (the `DeviceNameCipher` envelope) and password. Redacted like its parent — `description`
    /// (which `String(reflecting:)` also uses) and the mirror `dump` walks — because the password is the device's
    /// long-lived credential.
    public struct Device: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public let name: String
        public let password: String

        public init(name: String, password: String) {
            self.name = name
            self.password = password
        }

        public var description: String {
            "Device(<redacted>)"
        }

        public var customMirror: Mirror {
            Mirror(self, children: [], displayStyle: .struct)
        }
    }

    public let linkCode: String
    public let registrationId: Int
    public let device: Device

    public init(linkCode: String, registrationId: Int, device: Device) {
        self.linkCode = linkCode
        self.registrationId = registrationId
        self.device = device
    }

    public var description: String {
        "LinkDeviceRequest(<redacted>)"
    }

    /// `dump` walks the mirror, not `description`: no children, so the code and the password never print.
    public var customMirror: Mirror {
        Mirror(self, children: [], displayStyle: .struct)
    }
}

/// `PUT /devices/link` 200 response: the account the code belonged to and the device id the server assigned (2-5; the
/// primary is 1). The caller validates both before storing anything.
public struct LinkDeviceResponse: Codable, Equatable, Sendable {
    public let aci: String
    public let deviceId: Int

    public init(aci: String, deviceId: Int) {
        self.aci = aci
        self.deviceId = deviceId
    }
}
