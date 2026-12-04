import Foundation

/// The username link a scanned QR code may carry (MSGR-31.12-IOS): exactly the form the Username screen already builds
/// and shares (`UsernameModel.shareLink`, MSGR-4.9-IOS) — `<MSGR_BASE_URL>/u/<username>` — and nothing else. No new
/// wire format: this only reads that link back.
///
/// Invariants:
/// - The scheme is `https` and the host is the base URL's host (both case-insensitive); a user, password, port other
///   than the base's, query or fragment is refused.
/// - The path is the base URL's own path followed by exactly `u` and one segment, and that segment is a valid
///   `Username` (canonicalised: `Rowan.42` reads as `rowan.42`).
/// - A refusal is nil and never echoes the scanned text.
public enum UsernameLinkPayload {
    /// The path segment the share link puts before the username.
    public static let pathPrefix = "u"

    /// The username `text` links to under `base`, or nil when `text` is not a msgr username link for that base.
    public static func username(from text: String, base: URL) -> Username? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              host == base.host()?.lowercased(),
              components.user == nil, components.password == nil,
              components.port == base.port,
              components.query == nil, components.fragment == nil,
              let url = components.url
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let baseParts = base.pathComponents.filter { $0 != "/" }
        guard parts.count == baseParts.count + 2,
              Array(parts.prefix(baseParts.count)) == baseParts,
              parts[baseParts.count] == pathPrefix
        else { return nil }
        return Username(parts[baseParts.count + 1])
    }
}
