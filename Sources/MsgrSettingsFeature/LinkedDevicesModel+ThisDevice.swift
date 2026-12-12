import Foundation

/// Why "Unlink this iPad" did not erase the device. Payload-free: never a status, id or message.
public enum ThisDeviceUnlinkError: Error, Equatable, Sendable {
    /// The server did not accept the unlink (offline, 5xx, refused); nothing was erased.
    case failed
}

/// MSGR-32.8-IOS: what the Linked devices screen calls when "Unlink this iPad" is confirmed. The shell fills it with
/// the ONE coordinator that asks the server first (`DELETE /v1/devices/{id}`) and then erases this device — the screen
/// holds no key, id or file path and never erases anything itself.
public protocol ThisDeviceUnlinking: Sendable {
    /// Unlinks this device. Returns normally once the server accepted it and the device was erased (the link screen
    /// replaces this one); throws `.failed` when nothing was erased.
    func unlinkThisDevice() async throws(ThisDeviceUnlinkError)
}

public extension LinkedDevicesModel {
    /// Whether the screen offers "Unlink this iPad" (a seam was installed by the shell's account-mode gate).
    var offersUnlinkThisDevice: Bool {
        thisDevice != nil
    }

    /// The row was tapped: the confirmation comes up. Nothing is sent. Without the seam nothing happens.
    func requestUnlinkThisDevice() {
        guard thisDevice != nil else { return }
        pendingUnlinkThisDevice = true
    }

    /// The confirmation was dismissed or cancelled: nothing is sent and nothing is erased.
    func cancelUnlinkThisDevice() {
        pendingUnlinkThisDevice = false
    }

    /// The confirmation was accepted: the seam asks the server and erases the device. Returns whether it did; a refusal
    /// shows `.couldNotUnlinkThisDevice` and leaves everything in place.
    @discardableResult
    func confirmUnlinkThisDevice() async -> Bool {
        pendingUnlinkThisDevice = false
        guard let thisDevice, !isUnlinkingThisDevice else { return false }
        isUnlinkingThisDevice = true
        defer { isUnlinkingThisDevice = false }
        do {
            try await thisDevice.unlinkThisDevice()
        } catch {
            notice = .couldNotUnlinkThisDevice
            return false
        }
        if notice == .couldNotUnlinkThisDevice {
            notice = nil
        }
        return true
    }
}
