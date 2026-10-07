import Foundation

/// The server root the app talks to: the `MSGR_BASE_URL` build setting, surfaced through Info.plist.
///
/// Invariant: it is always an absolute `https://` URL with a host. App Transport Security is pinned strict in
/// project.yml, and this check refuses a plaintext or malformed URL before any request is built — at launch,
/// naming the key, rather than as a confusing transport error on the first route call.
public enum MsgrBaseURL {
    /// The Info.plist key (and build setting) that carries the base URL.
    public static let infoPlistKey = "MSGR_BASE_URL"

    /// Why a configured value was refused.
    public enum Problem: Error, Equatable, Sendable {
        /// The key is absent, not a string, or blank.
        case missing
        /// The value is not an absolute URL with a host.
        case malformed(String)
        /// The scheme is not `https`.
        case notHTTPS(String)
    }

    /// Validates a raw Info.plist value. Pure, so the rule is unit-tested; `requireFromMainBundle()` is the
    /// launch-time call site that turns a refusal into a fatal error.
    public static func validate(_ raw: Any?) -> Result<URL, Problem> {
        guard let string = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return .failure(.missing)
        }
        guard let url = URL(string: string), let scheme = url.scheme, let host = url.host(), !host.isEmpty else {
            return .failure(.malformed(string))
        }
        guard scheme.lowercased() == "https" else {
            return .failure(.notHTTPS(string))
        }
        return .success(url)
    }

    /// Reads and validates `MSGR_BASE_URL` from the main bundle's Info.plist; a refused value is a fatal error
    /// whose message names the key. Call once, from the composition root, at launch.
    public static func requireFromMainBundle() -> URL {
        switch validate(Bundle.main.object(forInfoDictionaryKey: infoPlistKey)) {
        case let .success(url):
            url
        case .failure(.missing):
            fatalError("\(infoPlistKey) is missing from Info.plist; set the MSGR_BASE_URL build setting")
        case .failure(.malformed):
            fatalError("\(infoPlistKey) in Info.plist is not an absolute URL")
        case .failure(.notHTTPS):
            fatalError("\(infoPlistKey) in Info.plist must be an https:// URL")
        }
    }
}
