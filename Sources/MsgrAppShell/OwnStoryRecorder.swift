import AVFoundation
import Foundation
import ImageIO
import MsgrProtocol
import MsgrStorage
import MsgrStoriesFeature
import UniformTypeIdentifiers

/// MSGR-23.17-IOS: the local record of the account's own post, so the Stories tab's My story card shows it and plays it
/// back. `StoryPostSender` calls `record` ONLY after the send returned (a thrown send records nothing), on the same
/// path in a DEBUG UI-test launch right after `UITestStoryPosts` recorded it. MsgrProtocol's story send stays "nothing
/// stored"; the shell owns this local copy (`StoryStore.recordOwnPost`, `own_stories`). Nothing here logs or reaches
/// the network.
struct OwnStoryRecorder: Sendable {
    let makeStore: @Sendable () throws -> StoryStore
    let now: @Sendable () -> Int64
    var attachmentStore: EncryptedAttachmentStore?

    /// The same photo resolution used to send standard-quality media.
    static let previewPixelSize = 2048

    /// Records `payload` as posted now. A failed write is dropped: the story already went out, so failing the post
    /// would make the composer offer to send it again.
    func record(_ payload: StoryComposePayload) {
        record(Self.ownStory(payload))
    }

    func record(_ story: NewOwnStory) {
        _ = try? makeStore().recordOwnPost(story, at: now())
    }

    /// Saves an encrypted copy and a frame; a remotely delivered story can still show its preview if playback fails.
    func recordVideo(at url: URL, caption: String?, localOnly: Bool) async -> Bool {
        let timestamp = now()
        let preview = await Self.videoPreview(at: url)
        let story = Self.ownMedia(kind: .video, content: .file(url), caption: caption, videoPreview: preview)
        let video = (try? attachmentStore?.storeOutgoing(fileAt: url)).map {
            OwnStoryVideo(file: $0, fileName: StoryMediaLoader.fileName(
                contentType: url.pathExtension.lowercased() == "mp4" ? "video/mp4" : "video/quicktime"
            ))
        }
        guard !localOnly || video != nil else { return false }
        do {
            try makeStore().recordOwnPost(story, at: timestamp, video: video)
            return video != nil
        } catch {
            if let video {
                try? attachmentStore?.delete(fileID: video.file.fileID)
            }
            return false
        }
    }

    private static func videoPreview(at url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: previewPixelSize, height: previewPixelSize)
        let duration = try? await asset.load(.duration)
        let seconds = duration?.seconds ?? 0
        let frameTime = CMTime(seconds: seconds.isFinite ? max(0, min(0.5, seconds / 2)) : 0, preferredTimescale: 600)
        let frame: CGImage
        if let sample = try? await generator.image(at: frameTime) {
            frame = sample.image
        } else if let first = try? await generator.image(at: .zero) {
            frame = first.image
        } else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, frame, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The stored form of `payload`: a text story's wire values, or a media story's kind, caption and — for a photo —
    /// the bounded JPEG re-encoded from pixels only, so none of the picked file's metadata is kept.
    static func ownStory(_ payload: StoryComposePayload) -> NewOwnStory {
        guard let media = payload.media else {
            return NewOwnStory(
                kind: .text, body: payload.body, background: payload.background, font: payload.font,
                linkURL: payload.link
            )
        }
        return ownMedia(kind: media.kind, content: media.content, caption: payload.caption)
    }

    static func ownMedia(
        kind: StoryMedia.Kind, content: StoryMedia.Content, caption: String?, videoPreview: Data? = nil
    ) -> NewOwnStory {
        let caption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = caption?.isEmpty == false ? caption : nil
        switch kind {
        case .photo: return NewOwnStory(kind: .photo, caption: body, preview: preview(content))
        case .video: return NewOwnStory(kind: .video, caption: body, preview: videoPreview)
        }
    }

    /// A JPEG of at most `previewPixelSize` on the long edge (orientation applied) through the send path's own
    /// `ImageMetadataStripper` — so no GPS / EXIF / TIFF / XMP survives — or nil when it does not decode.
    static func preview(_ content: StoryMedia.Content) -> Data? {
        switch content {
        case let .data(data): try? ImageMetadataStripper.strip(data, maxPixel: previewPixelSize).data
        case let .file(url): try? ImageMetadataStripper.strip(at: url, maxPixel: previewPixelSize).data
        }
    }
}
