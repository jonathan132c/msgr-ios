import Foundation

/// The `screenshotLock` kind (MSGR-33.16-IOS, docs/content-schema.md "Lock feedback").
///
/// `{"kind":"screenshotLock","locked":<bool>,"timestamp":<ms>,"v":1}` — its keys are already sorted, so the default
/// canonical encoder writes the doc's vector byte for byte. Sent 1:1 only, to the peer's devices, when this device's
/// lock state for the chat changes. A missing timestamp, or a `locked` that is not a JSON boolean, makes the document
/// Unsupported — never `false`, so a malformed report can never clear a banner.
extension ContentDocument.Wire {
    /// Writes a `screenshotLock`'s fields; any other document writes nothing.
    mutating func setScreenshotLock(_ document: ContentDocument) {
        guard case let .screenshotLock(locked, timestamp) = document else { return }
        kind = "screenshotLock"
        self.locked = ContentDocument.LenientBool(locked)
        self.timestamp = timestamp
    }

    /// The `screenshotPolicy` or `screenshotLock` these fields name (`document`'s one case for both), or nil.
    var screenshotDocument: ContentDocument? {
        kind == "screenshotLock" ? screenshotLock : screenshotPolicy
    }

    /// The `screenshotLock` these fields hold, or nil when the timestamp or the boolean is missing or mistyped.
    var screenshotLock: ContentDocument? {
        guard let timestamp, let locked = locked?.value else { return nil }
        return .screenshotLock(locked: locked, timestamp: timestamp)
    }
}
