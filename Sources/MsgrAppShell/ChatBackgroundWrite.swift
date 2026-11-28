import Foundation
import MsgrProtocol
import MsgrStorage

/// The one write behind `ConversationMessaging.setChatBackground` (MSGR-29.2-IOS), shared by the live messaging and the
/// DEBUG UI-test messaging so both store exactly what the conversation screen observes. A picked photo is re-encoded
/// through `ImageMetadataStripper` BEFORE it is stored — no GPS, EXIF, TIFF or maker notes, orientation baked in, the
/// long edge at most `maxPixel` — so the encrypted store never holds the original file; nil restores the default
/// background. Bytes that do not decode as an image are refused and nothing is written. Local only; nothing logs.
enum ChatBackgroundWrite {
    /// The long edge a stored background is downscaled to: enough for a full-screen iPhone background, small enough
    /// that every snapshot re-emit stays light.
    static let maxPixel = 1600

    static func store(_ imageData: Data?, conversationID: String, messages: MessageStore) throws {
        let stripped = try imageData.map { data throws(ImageStripError) in
            try ImageMetadataStripper.strip(data, maxPixel: maxPixel).data
        }
        try messages.setChatBackground(stripped, conversationID: conversationID)
    }
}
