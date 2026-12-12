import Foundation

/// MSGR-32.15-IOS: what a Linked devices screen is about. The shell derives it from `SettingsRowBuilder`'s
/// `linkedDevicesSurface`, so the account mode is the only input.
public enum LinkedDevicesScope: Equatable, Sendable {
    /// The phone: the account's device list, Link new device and Unlink.
    case account
    /// A linked device: only its own link status, from its own credential's device id.
    case thisDevice(id: Int)
}

/// A linked device's own link status, as `GET /devices` answered it.
public enum ThisDeviceStatus: Equatable, Sendable {
    /// The account lists this device: its name and dates.
    case linked(name: String, linkedAt: Date, lastActive: Date)
    /// The list loaded but does not contain this device's id: it was unlinked from the phone.
    case notListed
}

extension LinkedDevicesModel {
    /// Whether this model is a linked device's own-status screen (nothing links, lists or unlinks).
    var isThisDeviceScope: Bool {
        if case .thisDevice = scope {
            return true
        }
        return false
    }

    /// This device's own entry in the loaded list, in `.thisDevice` scope; nil otherwise or before it is listed.
    public var thisDevice: LinkedDeviceInfo? {
        guard case let .thisDevice(id) = scope else { return nil }
        return devices.first { $0.id == id }
    }

    /// This device's own link status: nil outside `.thisDevice` scope and before the first successful load (a FAILED
    /// load stays `.couldNotLoad`, never `.notListed`), `.notListed` when the load succeeded without this device.
    public var thisDeviceStatus: ThisDeviceStatus? {
        guard isThisDeviceScope, hasLoaded else { return nil }
        guard let device = thisDevice else { return .notListed }
        return .linked(
            name: LinkedDevicesPresenter.displayName(device),
            linkedAt: device.linkedAt,
            lastActive: device.lastActive
        )
    }

    /// The own-status card's text lines (name, "Linked <date>", "Last active <relative>"), nil unless `.linked`.
    func thisDeviceRow(now: Date, calendar: Calendar, locale: Locale) -> LinkedDeviceRow? {
        guard let device = thisDevice else { return nil }
        return LinkedDevicesPresenter.row(device, now: now, calendar: calendar, locale: locale)
    }
}
