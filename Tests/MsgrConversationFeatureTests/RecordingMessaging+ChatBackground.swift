import Foundation
import MsgrConversationFeature

/// MSGR-29.2-IOS: the recording fake's `setChatBackground` — records the call (the bytes or nil it was handed), then
/// throws when `failNextSetChatBackground()` armed it. Kept apart so `RecordingMessaging` stays within the type length.
extension RecordingMessaging {
    func failNextSetChatBackground() {
        chatBackgroundFailure.arm()
    }

    func setChatBackground(conversationID: String, imageData: Data?) async throws {
        let fails = chatBackgroundFailure.take()
        record(.setChatBackground(conversationID: conversationID, imageData: imageData))
        if fails {
            throw SendFailed()
        }
    }
}

/// A failure armed once and consumed by the next call. Thread-safe.
final class OneShotFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false

    func arm() {
        lock.withLock { armed = true }
    }

    /// Whether the failure was armed; disarms it.
    func take() -> Bool {
        lock.withLock {
            defer { armed = false }
            return armed
        }
    }
}
