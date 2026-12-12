import Foundation
import MsgrCore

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
    /// The scanner's Cancel button.
    public static let scanCancelButton = "Cancel"

    /// The confirmation raised by a scanned linking code, before anything is sent (MSGR-11.37-IOS). Static copy only:
    /// nothing from the scanned code is ever shown.
    public static let linkConfirmTitle = "Link this device?"
    /// The confirmation's explanation.
    public static let linkConfirmMessage =
        "It will be able to read and send messages as you. Only link a device you own."
    /// The confirmation's accept button.
    public static let linkConfirmButton = "Link"
    /// The confirmation's dismiss button.
    public static let linkCancelButton = "Cancel"

    /// MSGR-7.6-IOS: the decision raised once a linked device appeared. Static copy only.
    public static let historyTitle = "Transfer message history?"
    /// The decision's explanation.
    public static let historyMessage = "Send an end-to-end encrypted copy of all your messages and the last "
        + "\(HistoryTransferRules.mediaWindowDays) days of photos and files. Older media stays on this phone."
    /// Sends the archive.
    public static let historyTransferButton = "Transfer history"
    /// Tells the new device to start empty.
    public static let historyStartFreshButton = "Start fresh"
    /// Sends nothing.
    public static let historyCancelButton = "Cancel"
    /// The progress line while a decision is carried out.
    public static let historyTransferringText = "Sending your message history…"

    /// The row shown while the first `GET /devices` is in flight.
    public static let loadingText = "Loading your devices…"
    /// The status shown while a link waits for the other device to appear.
    public static let linkingText = "Waiting for the other device to finish linking…"
    /// What the list says when this phone is the account's only device.
    public static let emptyText =
        "No other devices are linked. Tap Link new device to use msgr on a computer or tablet."
    /// The button that retries a failed first load.
    public static let retryButton = "Try again"

    /// MSGR-32.15-IOS: a linked device's own-status card title, and what it says when the account no longer lists it.
    public static let thisDeviceTitle = "This iPad"
    public static let thisDeviceNotListedText = "This iPad is no longer linked to your account."
    /// Why a linked device offers no Link new device or Unlink.
    public static let thisDeviceNote = "Linking and unlinking devices is done on your phone."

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
        let formatters = Formatters(calendar: calendar, locale: locale)
        return devices
            .filter { !$0.isPrimary }
            .sorted { $0.id < $1.id }
            .map { row($0, now: now, formatters: formatters) }
    }

    /// The row for one `device` (MSGR-32.15-IOS: a linked device's own status card reads the same text).
    public static func row(
        _ device: LinkedDeviceInfo,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> LinkedDeviceRow {
        row(device, now: now, formatters: Formatters(calendar: calendar, locale: locale))
    }

    /// The two formatters a row reads, built once per `rows` call rather than once per device.
    private struct Formatters {
        let date: DateFormatter
        let relative: RelativeDateTimeFormatter

        init(calendar: Calendar, locale: Locale) {
            date = DateFormatter()
            date.calendar = calendar
            date.locale = locale
            date.timeZone = calendar.timeZone
            date.dateStyle = .medium
            date.timeStyle = .none
            relative = RelativeDateTimeFormatter()
            relative.calendar = calendar
            relative.locale = locale
            relative.unitsStyle = .full
            relative.dateTimeStyle = .named
        }
    }

    private static func row(_ device: LinkedDeviceInfo, now: Date, formatters: Formatters) -> LinkedDeviceRow {
        let dateFormatter = formatters.date
        let relative = formatters.relative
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
