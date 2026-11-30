import Foundation
import MsgrConversationFeature

/// MSGR-29.2-IOS: the recording fake's `setChatBackground` — records the call (the bytes or nil it was handed), then
/// throws when `failNextSetChatBackground()` armed it. Kept apart so `RecordingMessaging` stays within the type length.
extension RecordingMessaging {
    func failNextSetChatBackground() {
        chatBackgroundFailure.arm()
    }

    func setChatBackground(conversationID: String, photoURL: URL?) async throws {
        let imageData = try photoURL.map { try Data(contentsOf: $0) }
        let fails = chatBackgroundFailure.take()
        record(.setChatBackground(conversationID: conversationID, imageData: imageData))
        if fails {
            throw SendFailed()
        }
        await chatBackgroundWriteGate.waitIfHeld(imageData)
    }
}

actor ChatBackgroundWriteGate {
    private var held: (photo: Data, release: AsyncStream<Void>)?

    func hold(_ photo: Data, until release: AsyncStream<Void>) {
        held = (photo, release)
    }

    func waitIfHeld(_ photo: Data?) async {
        guard let held, photo == held.photo else { return }
        for await _ in held.release {}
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
