import Foundation

/// MSGR-4.32-IOS: which input decided the body of a notification the extension completed. A closed-app device run
/// showed "New message" while "Show message text" was on, and no off-device shape reproduces it — so every completed
/// alert records ONE fixed reason token (plus, for an unreadable input, the error's TYPE name), read in Console.app
/// (docs/manual-tests.md's MSGR-4.32-IOS section) to file the real cause as its own fix ticket.
///
/// Invariants:
/// - Carries only a `Token` and an error type name (or a fixed `LaunchReason` identifier) — never message text, a
///   title, a conversation or message id, or key material. `logMessage` is the ONLY string the extension's logger
///   receives (`NotificationBodyReasonLog`), so these two fields are everything that reaches the log.
/// - Decides nothing: the body is still `NotificationPreviewGate`'s (MSGR-4.10-IOS). `decided` names the first input,
///   in the gate's own order, that kept the text hidden, so `.textShown` is reported exactly when the gate allowed it.
public struct NotificationBodyReason: Equatable, Sendable {
    /// The fixed vocabulary; the raw values are what is logged.
    public enum Token: String, CaseIterable, Sendable {
        /// The gate allowed the text: setting on, App lock known off, text found.
        case textShown = "text-shown"
        /// "Show message text" is stored off.
        case previewsOff = "previews-off"
        /// "Show message text" could not be read (fail-closed).
        case previewsUnreadable = "previews-unreadable"
        /// App lock is stored on.
        case appLockOn = "app-lock-on"
        /// The App lock flag could not be read (fail-closed).
        case appLockUnreadable = "app-lock-unreadable"
        /// No stored message had text to show (an attachment, a blank text).
        case textAbsent = "text-absent"
        /// The message-text lookup failed.
        case textLookupFailed = "text-lookup-failed"
        /// No App Group container, or the database could not be opened: the original alert.
        case storeOpenFailed = "store-open-failed"
        /// The registration could not be read from the Keychain: the original alert.
        case keychainUnavailable = "keychain-unavailable"
        /// The relay client could not be built (unusable relay URL): the original alert.
        case clientUnavailable = "client-unavailable"
        /// The run was stopped by the extension's expiry: the original alert.
        case drainExpired = "drain-expired"
        /// The drain threw (network or storage): the original alert.
        case drainFailed = "drain-failed"
        /// The drain did not reach its end (out of budget, an envelope left for the app): the original alert.
        case drainIncomplete = "drain-incomplete"
        /// The drain stored something no text announces (Undecryptable, Unsupported, poison): the original alert.
        case storedUnannounced = "stored-unannounced"
        /// A store read or the extension-notified mark failed after the drain: the original alert.
        case storeFailed = "store-failed"
        /// A reaction notification (its body never carries message text).
        case reaction
        /// Nothing to announce: the empty content.
        case nothingNew = "nothing-new"
        /// MSGR-33.10-IOS: the message's chat is locked (its screenshot requirement applies while this device allows
        /// screenshots, or that could not be read): the content-free "New message", no title, no text.
        case screenshotLocked = "screenshot-locked"
    }

    public let token: Token
    /// The unreadable input's error TYPE name (`String(describing: type(of:))`) or a fixed `LaunchReason` identifier.
    public let errorType: String?

    public init(_ token: Token, errorType: String? = nil) {
        self.token = token
        self.errorType = errorType
    }

    /// `token` with the type name of `error` — never its description, which could carry a payload.
    public init(_ token: Token, error: any Error) {
        self.init(token, errorType: String(describing: type(of: error)))
    }

    /// The one line the logger receives: fixed tokens and a type name only.
    public var logMessage: String {
        "body-reason=\(token.rawValue) error=\(errorType ?? "none")"
    }

    /// The input that decided a rewrite's body, in `NotificationPreviewGate`'s order: the setting, then App lock,
    /// then the text. `textFound` is whether the gate had text; `lookupError` the first failed lookup, if any.
    static func decided(
        previews: Result<Bool, some Error>,
        appLock: Result<Bool, some Error>,
        textFound: Bool,
        lookupError: (any Error)?
    ) -> NotificationBodyReason {
        switch previews {
        case let .failure(error): return NotificationBodyReason(.previewsUnreadable, error: error)
        case .success(false): return NotificationBodyReason(.previewsOff)
        case .success(true): break
        }
        switch appLock {
        case let .failure(error): return NotificationBodyReason(.appLockUnreadable, error: error)
        case .success(true): return NotificationBodyReason(.appLockOn)
        case .success(false): break
        }
        if textFound {
            return NotificationBodyReason(.textShown)
        }
        if let lookupError {
            return NotificationBodyReason(.textLookupFailed, error: lookupError)
        }
        return NotificationBodyReason(.textAbsent)
    }
}
