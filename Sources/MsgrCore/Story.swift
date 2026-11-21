import Foundation

/// Shared story invariants. Times are integer milliseconds; receipt never extends a sender's 24-hour lifetime.
public enum StoryRules {
    public static let lifetimeMilliseconds: Int64 = 86_400_000
    public static let backgrounds: Set<String> = [
        "#3E6B14", "#1F5F8B", "#6B3FA0", "#B4532A", "#1C2226", "#A8325E",
    ]
    public static let fonts: Set<String> = ["display", "body", "mono"]
    /// The longest text-story body the composer accepts, in characters (MSGR-23.14-IOS, StoryCompose.dc.html).
    public static let maxBodyLength = 700

    public static func expiry(timestamp: Int64, receivedAt: Int64) -> Int64? {
        guard timestamp >= 0, receivedAt >= 0 else { return nil }
        let (expiry, overflow) = min(timestamp, receivedAt).addingReportingOverflow(lifetimeMilliseconds)
        return overflow ? nil : expiry
    }

    public static func isSecureLink(_ raw: String) -> Bool {
        guard let url = URLComponents(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }
}

/// Content-free discard vocabulary. Only these reasons may cross into a diagnostic reporter.
public enum StoryDiscardReason: String, Equatable, Sendable {
    case disabled
    case unauthorized
    case malformed
    case expired
    case duplicate
    case decryptionRefused
}
