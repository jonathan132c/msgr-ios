import Foundation

/// What a GIF row draws once its stored bytes were read and decoded (MSGR-5.15-IOS).
public enum GIFRendering: Equatable, Sendable {
    /// The bytes decoded: `AnimatedGIFView` plays them, looping.
    case animated(GIFAnimation)
    /// The bytes did not decode as a GIF (or could not be read): the existing generic file row instead.
    case fallback(AttachmentRowContent)
}

public extension ConversationModel {
    /// Reads a stored GIF row's bytes ONLY through `ConversationAttachmentAccess.imageData` (local, never the network)
    /// and decodes them off the main actor. Re-derived from the current rows, never trusted from the view: nil unless
    /// `messageID`'s file at `position` is a `.gif` row. Bytes that do not decode as a GIF — or a read that throws —
    /// yield the generic file row (`ConversationPresenter.gifFallback`), so a malformed GIF never crashes the screen.
    /// Cancelling the calling task (the row's `.task` ending) cancels the decode too, and then yields nil.
    func gifRendering(messageID: String, position: Int) async -> GIFRendering? {
        guard let content = rows.first(where: { $0.id == messageID })?.attachments.first(where: {
            $0.position == position
        }), let fallback = ConversationPresenter.gifFallback(content) else { return nil }
        guard let data = try? await attachmentAccess.imageData(messageID: messageID, position: position) else {
            return Task.isCancelled ? nil : .fallback(fallback)
        }
        let decode = Task.detached(priority: .userInitiated) { GIFFrameDecoder.decode(data) }
        // A detached task does not inherit the row's cancellation: forward it, so a row scrolled away stops decoding.
        let animation = await withTaskCancellationHandler {
            await decode.value
        } onCancel: {
            decode.cancel()
        }
        // A cancelled decode is not a malformed GIF: draw nothing, so the row decodes again when it reappears.
        guard !Task.isCancelled else { return nil }
        return animation.map(GIFRendering.animated) ?? .fallback(fallback)
    }
}
