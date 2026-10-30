import Foundation
import MsgrAPI
import MsgrCore

/// One device of the account as the Linked devices screen shows it (MSGR-7.3-IOS), from `GET /devices`.
public struct LinkedDeviceInfo: Identifiable, Equatable, Sendable {
    /// The primary device's id: this phone. It is counted but never listed or unlinked.
    public static let primaryDeviceId = 1

    public let id: Int
    /// The name the device sent, or nil.
    public let name: String?
    public let linkedAt: Date
    public let lastActive: Date

    public init(id: Int, name: String?, linkedAt: Date, lastActive: Date) {
        self.id = id
        self.name = name
        self.linkedAt = linkedAt
        self.lastActive = lastActive
    }

    /// Whether this is the phone itself.
    public var isPrimary: Bool {
        id == Self.primaryDeviceId
    }
}

/// Lists and unlinks the account's devices (`GET /devices`, `DELETE /devices/{id}`). The live one is
/// `ClientDeviceList`; tests and DEBUG UI-test launches use stubs.
public protocol DeviceListing: Sendable {
    /// Every device of the account, this phone included.
    func devices() async throws -> [LinkedDeviceInfo]
    /// Unlinks one linked device.
    func unlink(deviceId: Int) async throws
}

/// Why linking a scanned device failed, as this screen distinguishes it.
public enum DeviceLinkError: Error, Equatable, Sendable {
    /// The account already has 5 devices (409).
    case limitReached
    /// Anything else: the new device went away, the network, an unreadable identity.
    case failed
}

/// Links the new device that showed `payload`: mints a link code, seals the provisioning envelope with this phone's
/// identity key pair and relays it (`POST /devices/link-code`, `PUT /provisioning/{address}`). The shell fills it with
/// MsgrProtocol's `DeviceLinker`, so this target never sees a key: the seam carries only the parsed QR payload.
public protocol DeviceLinking: Sendable {
    func link(_ payload: LinkingQRPayload) async throws(DeviceLinkError)
}

/// What the phone's owner chose for a device that just linked (MSGR-7.6-IOS). Cancel is not a choice: it calls nothing.
public enum HistoryTransferChoice: Equatable, Sendable {
    /// Send an encrypted archive of all text and the last 45 days of media.
    case transfer
    /// Tell the new device to start with no history; no archive and no key exist.
    case startFresh
}

/// Why a history decision did not reach the new device. Payload-free.
public enum HistoryTransferError: Error, Equatable, Sendable {
    /// The device is no longer linked (unlinked, revoked) or was never this link session's: nothing was sent.
    case recipientUnavailable
    /// Anything else: the archive, an upload or the relay failed. The new device holds no key.
    case failed
}

/// Carries out the owner's decision for the device `deviceId` that this screen's last link added (MSGR-7.6-IOS). The
/// shell fills it with MsgrProtocol's `HistoryTransfer` over the encrypted stores; this target never sees a message,
/// a file or a key — the seam carries only the choice and the device id.
public protocol HistoryTransferring: Sendable {
    func complete(_ choice: HistoryTransferChoice, deviceId: Int) async throws(HistoryTransferError)
}

/// `DeviceListing` over an authenticated `MsgrClient`. Nothing here logs.
public struct ClientDeviceList: DeviceListing {
    let client: MsgrClient

    public init(client: MsgrClient) {
        self.client = client
    }

    public func devices() async throws -> [LinkedDeviceInfo] {
        try await client.listDevices().devices.map { device in
            LinkedDeviceInfo(
                id: device.deviceId,
                name: device.name,
                linkedAt: Date(timeIntervalSince1970: TimeInterval(device.created) / 1000),
                lastActive: Date(timeIntervalSince1970: TimeInterval(device.lastSeen) / 1000)
            )
        }
    }

    public func unlink(deviceId: Int) async throws {
        try await client.unlinkDevice(id: deviceId)
    }
}
