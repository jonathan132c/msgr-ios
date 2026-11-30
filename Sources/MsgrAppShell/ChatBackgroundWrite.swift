import Foundation
import MsgrProtocol
import MsgrStorage

/// The one write behind `ConversationMessaging.setChatBackground` (MSGR-29.2-IOS), shared by the live messaging and the
/// DEBUG UI-test messaging so both store exactly what the conversation screen observes. A picked photo is re-encoded
/// through `ImageMetadataStripper` BEFORE it is stored — no GPS, EXIF, TIFF or maker notes, orientation baked in, the
/// long edge at most `maxPixel` — so the encrypted store never holds the original file; nil restores the default
/// background. Bytes that do not decode as an image are refused and nothing is written. Local only; nothing logs.
enum ChatBackgroundWrite {
    /// The long edge a stored background is downscaled to for a full-screen iPhone background.
    static let maxPixel = 1600

    /// Keep photo writes in enqueue order while letting messaging continue during the re-encode.
    static let encodeQueue = DispatchQueue(label: "msgr.chat-background.write", qos: .userInitiated)

    /// MSGR-11.202-IOS: a removal (nil) needs only the database write, so it skips `encodeQueue` and never waits for
    /// a photo another conversation is still encoding. Ordering holds without the queue: `MessageStore` serializes
    /// every write on the database's one queue, and `ChatBackgroundChanges` starts a conversation's next write only
    /// after its previous one returned.
    static func store(
        _ photoURL: URL?,
        conversationID: String,
        messages: MessageStore,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let queue = photoURL == nil ? DispatchQueue.global(qos: .userInitiated) : encodeQueue
        try await withCheckedThrowingContinuation(isolation: isolation) { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let stripped = try photoURL.map {
                        try ImageMetadataStripper.strip(at: $0, maxPixel: maxPixel).data
                    }
                    try messages.setChatBackground(stripped, conversationID: conversationID)
                })
            }
        }
    }
}
