import Foundation
import MsgrProtocol
import MsgrStorage
import MsgrStoriesFeature

/// MSGR-23.17-IOS: the local record of the account's own post, so the Stories tab's My story card shows it and plays it
/// back. `StoryPostSender` calls `record` ONLY after the send returned (a thrown send records nothing), on the same
/// path in a DEBUG UI-test launch right after `UITestStoryPosts` recorded it. MsgrProtocol's story send stays "nothing
/// stored"; the shell owns this local copy (`StoryStore.recordOwnPost`, `own_stories`). Nothing here logs or reaches
/// the network.
struct OwnStoryRecorder: Sendable {
    let makeStore: @Sendable () throws -> StoryStore
    let now: @Sendable () -> Int64

    /// The long edge of a photo story's stored preview: the 56 pt card image at 3x.
    static let previewPixelSize = 168

    /// Records `payload` as posted now. A failed write is dropped: the story already went out, so failing the post
    /// would make the composer offer to send it again.
    func record(_ payload: StoryComposePayload) {
        _ = try? makeStore().recordOwnPost(Self.ownStory(payload), at: now())
    }

    /// The stored form of `payload`: a text story's wire values, or a media story's kind, caption and — for a photo —
    /// a small preview re-encoded from pixels only, so none of the picked file's metadata is kept.
    static func ownStory(_ payload: StoryComposePayload) -> NewOwnStory {
        guard let media = payload.media else {
            return NewOwnStory(
                kind: .text, body: payload.body, background: payload.background, font: payload.font,
                linkURL: payload.link
            )
        }
        switch media.kind {
        case .photo:
            return NewOwnStory(kind: .photo, caption: payload.caption, preview: preview(media.content))
        case .video:
            return NewOwnStory(kind: .video, caption: payload.caption)
        }
    }

    /// A JPEG of at most `previewPixelSize` on the long edge (orientation applied) through the send path's own
    /// `ImageMetadataStripper` — so no GPS / EXIF / TIFF / XMP survives — or nil when it does not decode.
    static func preview(_ content: StoryMedia.Content) -> Data? {
        let bytes: Data? = switch content {
        case let .data(data): data
        case let .file(url): try? Data(contentsOf: url)
        }
        guard let bytes else { return nil }
        return try? ImageMetadataStripper.strip(bytes, maxPixel: previewPixelSize).data
    }
}
