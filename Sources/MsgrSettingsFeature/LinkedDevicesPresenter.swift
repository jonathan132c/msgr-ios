import Foundation

/// What one row of the Linked devices list shows (MSGR-7.3-IOS). `accessibilityIdentifier` is
/// `linked-device-row-<id>`.
public struct LinkedDeviceRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    /// "Linked <date>".
    public let linkedText: String
    /// "Last active <relative>".
    public let lastActiveText: String

    public var accessibilityIdentifier: String {
        "linked-device-row-\(id)"
    }

    /// The row's spoken summary.
    public var accessibilityLabel: String {
        "\(name), \(linkedText), \(lastActiveText)"
    }
}

/// Turns the device list into the screen's text. Pure, with the clock, calendar and locale injected, so every string
/// is pinned by `swift test` without a simulator.
public enum LinkedDevicesPresenter {
    /// What a device that sent no name (or a blank one) is called.
    public static let unnamedDevice = "New device"

    /// The screen's title.
    public static let title = "Linked devices"
    /// The Link new device button.
    public static let linkButton = "Link new device"
    /// What the camera-denied scanner says.
    public static let cameraDeniedText = "Allow camera access in Settings to scan the code your other device shows."

    /// "Linked devices N of 5", the header line under the title.
    public static func countText(_ count: Int) -> String {
        "\(count) of \(LinkedDevicesModel.limit)"
    }

    /// The name a row and the "Linked: <name>" notice use.
    public static func displayName(_ device: LinkedDeviceInfo) -> String {
        let trimmed = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unnamedDevice : trimmed
    }

    /// The rows for `devices` (the phone excluded), in id order.
    public static func rows(
        _ devices: [LinkedDeviceInfo],
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [LinkedDeviceRow] {
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.locale = locale
        dateFormatter.timeZone = calendar.timeZone
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none
        let relative = RelativeDateTimeFormatter()
        relative.calendar = calendar
        relative.locale = locale
        relative.unitsStyle = .full
        relative.dateTimeStyle = .named
        return devices
            .filter { !$0.isPrimary }
            .sorted { $0.id < $1.id }
            .map { device in
                // A clock skewed ahead of ours never reads as "in 2 minutes".
                let lastActive = relative.localizedString(for: min(device.lastActive, now), relativeTo: now)
                return LinkedDeviceRow(
                    id: device.id,
                    name: displayName(device),
                    linkedText: "Linked \(dateFormatter.string(from: device.linkedAt))",
                    lastActiveText: "Last active \(lastActive)"
                )
            }
    }
}
