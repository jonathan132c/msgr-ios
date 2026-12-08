import Foundation
import MsgrCore
import MsgrStorage

/// MSGR-23.9-IOS: photo and video stories. They reuse the owners they sit between rather than re-implementing either:
/// - the media takes the MSGR-5.5-IOS attachment front half (`prepare`: every image re-encoded WITHOUT metadata by
///   `ImageMetadataStripper` — GPS / EXIF gone on this production path, so no UI path can skip it — or a GIF by
///   `GIFSanitizer`; every video re-muxed WITHOUT its container metadata, QuickTime location included, by
///   `VideoMetadataStripper`, and refused when it cannot be; the sealed-size cap before any request; a fresh
///   `AttachmentCipher` key and nonce; ONE
///   `POST /attachments/upload-url` + PUT of only the ciphertext via `upload(_:through:key:nonce:)`), with no
///   conversation row and no local copy (the link-preview precedent: a story is not a message);
/// - the post is ONE `ContentDocument.Story(attachment:caption:)` — no text, the docs/content-schema.md story vector
///   shape, unchanged on the wire — built once around the ONE uploaded pointer and handed to the story send path its
///   audience already uses: `postStory` for My story and a custom list (MSGR-23.14-IOS / MSGR-23.16-IOS) or
///   `submitGroup` with envelope type `story` for a group (MSGR-23.15-IOS). Every recipient therefore gets the same
///   attachment pointer and the object store holds one ciphertext.
///
/// The audience is resolved BEFORE the upload, so an unknown group or list uploads nothing — and an EMPTY My story or
/// list audience (no accepted, unblocked direct chat; every list member since blocked or pending) uploads nothing
/// either and posts to nobody without an error, as `postStory` does (MSGR-11.178-IOS). A video longer than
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
        guard !recipients.isEmpty else { return nextTimestamp() }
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
        guard !recipients.isEmpty else { return nextTimestamp() }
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

    /// The attachment front half of `sendAttachment`, without a conversation: strip (images by `prepare`, videos by
    /// `VideoMetadataStripper`), cap, seal under a fresh key and nonce, one upload. The outbox file and every plaintext
    /// temp file are deleted on every path; no local copy is kept.
    func uploadStoryMedia(
        _ source: OutgoingAttachmentSource
    ) async throws(MessageSendFailure) -> ContentDocument.Attachment {
        var temporaries: [URL] = []
        defer { Self.removeTemporaries(temporaries) }
        return try await uploadMedia(source, temporaries: &temporaries).file
    }

    /// The pointer of one uploaded capture and the stripped plaintext it was sealed from (still on disk or in memory
    /// while the caller's `temporaries` live), so a caller can keep its own local copy (MSGR-31.14-IOS).
    struct UploadedMedia {
        let file: ContentDocument.Attachment
        let content: OutgoingAttachmentSource.Content
    }

    /// A stripped capture sealed into its outbox file, not yet uploaded (MSGR-31.14-IOS): everything a pointer carries
    /// except the object-store id the upload mints.
    struct SealedMedia {
        let prepared: PreparedAttachment
        let durationMs: Int64?
        let key: Data
        let nonce: Data
        let outbox: URL
        let sealed: SealedAttachment
        /// The source's view-once flag (MSGR-31.15-IOS), carried on every pointer this capture's messages name.
        let viewOnce: Bool

        /// The pointer naming `attachmentId`.
        func file(attachmentId: String) -> ContentDocument.Attachment {
            ContentDocument.Attachment(
                attachmentId: attachmentId,
                contentType: prepared.contentType,
                digest: sealed.digest,
                duration: durationMs,
                fileName: prepared.fileName,
                height: prepared.height,
                key: key,
                nonce: nonce,
                size: sealed.plaintextSize,
                viewOnce: viewOnce,
                width: prepared.width
            )
        }
    }

    /// The shared front half (MSGR-23.9-IOS stories, MSGR-31.14-IOS camera sends): strip, seal, then ONE upload.
    /// Plaintext temp files and the outbox ciphertext are added to `temporaries` for the caller to delete.
    func uploadMedia(
        _ source: OutgoingAttachmentSource,
        standardVideoSize: Bool = false,
        temporaries: inout [URL]
    ) async throws(MessageSendFailure) -> UploadedMedia {
        let media = try await sealMedia(
            source, standardVideoSize: standardVideoSize, originalImageSize: false, temporaries: &temporaries
        )
        let target = try await uploadSealed(media.sealed, from: media.outbox)
        return UploadedMedia(file: media.file(attachmentId: target.attachmentId), content: media.prepared.content)
    }

    /// The local half of `uploadMedia`, no request: strip (images by `prepare`, videos by `VideoMetadataStripper`),
    /// cap, seal under a fresh key and nonce into an outbox file (added to `temporaries`).
    ///
    /// MSGR-31.14-IOS: `standardVideoSize` fits a video within the standard 1280 × 720 (camera sends), and a video
    /// source without a `durationMs` (a camera capture) gets the length the strip measured on its pointer.
    ///
    /// MSGR-31.6-IOS: `originalImageSize` (an HD camera send) keeps a photo at its original resolution instead of the
    /// standard 2048 px long edge — still re-encoded from its decoded pixels with no metadata dictionary.
    func sealMedia(
        _ source: OutgoingAttachmentSource,
        standardVideoSize: Bool,
        originalImageSize: Bool,
        temporaries: inout [URL]
    ) async throws(MessageSendFailure) -> SealedMedia {
        let prepared: PreparedAttachment
        var duration = source.durationMs
        if source.contentType.lowercased().hasPrefix("video/") {
            let video = try await prepareStoryVideo(
                source, standardSize: standardVideoSize, temporaries: &temporaries
            )
            prepared = video.prepared
            duration = duration ?? video.durationMs
        } else {
            prepared = try Self.prepare(source, maxPixel: originalImageSize ? .max : AttachmentLimits.maxImagePixel)
        }
        guard AttachmentLimits.fits(plaintextCount: prepared.size) else { throw .attachmentTooLarge }
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let outbox = attachmentStore.outbox.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
        temporaries.append(outbox)
        let sealed = try sealCapped(prepared.content, to: outbox, key: key, nonce: nonce)
        return SealedMedia(
            prepared: prepared, durationMs: duration, key: key, nonce: nonce, outbox: outbox, sealed: sealed,
            viewOnce: source.viewOnce
        )
    }

    /// Deletes every plaintext temp file a front half wrote.
    static func removeTemporaries(_ temporaries: [URL]) {
        for url in temporaries {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The story video re-muxed WITHOUT its metadata (location included) into a protected temp file under the
    /// attachment store's `tmp/` (purged at cold launch should this process die first). Anything that cannot be
    /// stripped is `.attachmentUploadFailed` before any request.
    ///
    /// MSGR-11.178-IOS: a passthrough re-mux comes out about the size of its input, so an INPUT already over the cap is
    /// `.attachmentTooLarge` before it is copied or re-muxed — no long re-write for a guaranteed refusal. The cap on
    /// the stripped file in `uploadStoryMedia` stays the authoritative one. A `standardSize` re-encode can shrink a
    /// clip below the cap, so with `standardSize` the stripper decides it once it knows whether the clip is downscaled
    /// (a clip within the standard size is still a passthrough, refused before its export).
    private func prepareStoryVideo(
        _ source: OutgoingAttachmentSource,
        standardSize: Bool,
        temporaries: inout [URL]
    ) async throws(MessageSendFailure) -> (prepared: PreparedAttachment, durationMs: Int64) {
        let inputSize = Self.byteCount(of: source.content)
        if !standardSize, let inputSize, !AttachmentLimits.fits(plaintextCount: inputSize) {
            throw .attachmentTooLarge
        }
        let directory = attachmentStore.temporary
        do throws(AttachmentStoreError) {
            try attachmentStore.prepareDirectory(directory)
        } catch {
            throw .attachmentUploadFailed
        }
        let input: URL
        switch source.content {
        case let .file(url):
            input = url
        case let .data(data):
            input = directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
            temporaries.append(input)
            do throws(AttachmentCipherError) {
                let handle = try ProtectedFile.create(at: input)
                defer { try? handle.close() }
                try ProtectedFile.write(data, to: handle)
            } catch {
                throw .attachmentUploadFailed
            }
        }
        let stripped = directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
            .appendingPathExtension(source.contentType.lowercased() == "video/mp4" ? "mp4" : "mov")
        temporaries.append(stripped)
        let measured: VideoMetadataStripper.Stripped
        do throws(VideoMetadataStripper.Failure) {
            measured = try await VideoMetadataStripper.strip(
                input, contentType: source.contentType, to: stripped, standardSize: standardSize,
                inputByteCount: inputSize
            )
        } catch {
            throw error == .tooLarge ? .attachmentTooLarge : .attachmentUploadFailed
        }
        try? attachmentStore.protect(stripped)
        guard let bytes = try? FileManager.default.attributesOfItem(atPath: stripped.path)[.size] as? NSNumber else {
            throw .attachmentUploadFailed
        }
        let prepared = PreparedAttachment(
            content: .file(stripped),
            size: bytes.int64Value,
            contentType: source.contentType,
            fileName: source.fileName,
            width: nil,
            height: nil
        )
        return (prepared, measured.durationMs)
    }

    /// The byte count of a story video's input; nil when a file's size cannot be read (the strip then refuses it).
    private static func byteCount(of content: OutgoingAttachmentSource.Content) -> Int64? {
        switch content {
        case let .data(data):
            return Int64(data.count)
        case let .file(url):
            let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            return size?.int64Value
        }
    }
}
