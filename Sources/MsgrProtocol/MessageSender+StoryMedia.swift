import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.9-IOS: photo and video stories. They reuse the owners they sit between rather than re-implementing either:
/// - the media takes the MSGR-5.5-IOS attachment front half (`prepare`: every image re-encoded WITHOUT metadata by
///   `ImageMetadataStripper` — GPS / EXIF gone on this production path, so no UI path can skip it — or a GIF by
///   `GIFSanitizer`; the sealed-size cap before any request; a fresh `AttachmentCipher` key and nonce; ONE
///   `POST /attachments/upload-url` + PUT of only the ciphertext via `upload(_:through:key:nonce:)`), with no
///   conversation row and no local copy (the link-preview precedent: a story is not a message);
/// - the post is ONE `ContentDocument.Story(attachment:caption:)` — no text, the docs/content-schema.md story vector
///   shape, unchanged on the wire — built once around the ONE uploaded pointer and handed to the story send path its
///   audience already uses: `postStory` for My story and a custom list (MSGR-23.14-IOS / MSGR-23.16-IOS) or
///   `submitGroup` with envelope type `story` for a group (MSGR-23.15-IOS). Every recipient therefore gets the same
///   attachment pointer and the object store holds one ciphertext.
///
/// The audience is resolved BEFORE the upload, so an unknown group or list uploads nothing. A video longer than
/// `StoryRules.maxVideoMilliseconds` (or without a length) and a caption over `StoryRules.maxCaptionLength` are
/// `.invalidStory` before any request; the composer refuses both first. No own-device sync, nothing stored, nothing
/// logged.
public extension MessageSender {
    /// Posts a photo or video story to My story and returns its timestamp.
    @discardableResult
    func sendMediaStory(
        _ media: OutgoingAttachmentSource,
        caption: String?
    ) async throws(MessageSendFailure) -> Int64 {
        let local = try localAddress()
        let recipients = try storage { try messages.storyAudience(excludingAci: local.name) }
        let story = try await mediaStory(media, caption: caption, groupId: nil)
        try await postStory(story, to: recipients)
        return story.timestamp
    }

    /// Posts a photo or video story to the group `groupID` (one group send, envelope type `story`) and returns its
    /// timestamp. A group this account does not hold as a member is `.conversationNotFound` and nothing is uploaded.
    @discardableResult
    func sendGroupMediaStory(
        _ media: OutgoingAttachmentSource,
        caption: String?,
        groupID: String,
        groups: GroupStore
    ) async throws(MessageSendFailure) -> Int64 {
        guard let record = try storage({ try groups.group(id: groupID) }), record.membership == .member else {
            throw .conversationNotFound
        }
        let story = try await mediaStory(media, caption: caption, groupId: record.id)
        try await submitGroup(
            .story(story),
            timestamp: story.timestamp,
            record: record,
            groups: groups,
            keys: .distribute,
            envelopeType: EnvelopeProcessor.storyType
        )
        return story.timestamp
    }

    /// Posts a photo or video story to the custom list `listID` (its members re-checked at post time, the
    /// `sendListStory` rule) and returns its timestamp. An unknown list is `.conversationNotFound` and nothing is
    /// uploaded.
    @discardableResult
    func sendListMediaStory(
        _ media: OutgoingAttachmentSource,
        caption: String?,
        listID: String,
        lists: StoryListStore
    ) async throws(MessageSendFailure) -> Int64 {
        let local = try localAddress()
        guard let members = try storage({ try lists.members(listID: listID) }) else {
            throw .conversationNotFound
        }
        let recipients = try storage { try messages.storyAudience(limitedTo: members, excludingAci: local.name) }
        let story = try await mediaStory(media, caption: caption, groupId: nil)
        try await postStory(story, to: recipients)
        return story.timestamp
    }
}

extension MessageSender {
    /// The story document for `media`: validated, uploaded ONCE, then wrapped with its trimmed caption (blank → none).
    func mediaStory(
        _ media: OutgoingAttachmentSource,
        caption: String?,
        groupId: String?
    ) async throws(MessageSendFailure) -> ContentDocument.Story {
        let trimmed = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = trimmed?.isEmpty == false ? trimmed : nil
        if let kept, kept.count > StoryRules.maxCaptionLength {
            throw .invalidStory
        }
        if media.contentType.lowercased().hasPrefix("video/") {
            guard let length = media.durationMs, StoryRules.isAcceptedVideo(milliseconds: length) else {
                throw .invalidStory
            }
        }
        let file = try await uploadStoryMedia(media)
        guard let story = ContentDocument.Story(
            timestamp: nextTimestamp(), attachment: file, caption: kept, groupId: groupId
        ) else { throw .invalidStory }
        return story
    }

    /// The attachment front half of `sendAttachment`, without a conversation: strip (images), cap, seal under a fresh
    /// key and nonce, one upload. The outbox file is deleted on every path; no local copy is kept.
    func uploadStoryMedia(
        _ source: OutgoingAttachmentSource
    ) async throws(MessageSendFailure) -> ContentDocument.Attachment {
        let prepared = try Self.prepare(source)
        guard AttachmentLimits.fits(plaintextCount: prepared.size) else { throw .attachmentTooLarge }
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let outbox = attachmentStore.outbox.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
        defer { try? FileManager.default.removeItem(at: outbox) }
        let upload = try await upload(prepared.content, through: outbox, key: key, nonce: nonce)
        return ContentDocument.Attachment(
            attachmentId: upload.target.attachmentId,
            contentType: prepared.contentType,
            digest: upload.sealed.digest,
            duration: source.durationMs,
            fileName: prepared.fileName,
            height: prepared.height,
            key: key,
            nonce: nonce,
            size: upload.sealed.plaintextSize,
            viewOnce: false,
            width: prepared.width
        )
    }
}
