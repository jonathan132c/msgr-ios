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

    /// Keep background writes in enqueue order while letting messaging continue during the re-encode.
    private static let queue = DispatchQueue(label: "msgr.chat-background.write", qos: .userInitiated)

    static func store(
        _ photoURL: URL?,
        conversationID: String,
        messages: MessageStore,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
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
