import Foundation

/// A user-chosen name for one linked device ("Jon's iPhone"). Trimmed of surrounding whitespace and
/// capped at `maxLength` characters so it fits the device list and the sync payload.
public struct DeviceName: Equatable, Hashable, Sendable {
    public static let maxLength = 50

    public let value: String

    /// Returns nil when the trimmed input is empty.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        value = String(trimmed.prefix(Self.maxLength))
    }
}
