import Foundation
import MsgrCore
import MsgrStorage

/// What one camera send did (MSGR-31.14-IOS): the message id stored per chat, the chats whose send failed (their row
/// stays pending — the conversation's usual retry state — or, for a chat that could not be resolved, was never
/// written), and whether the My story leg failed.
public struct CaptureSendOutcome: Equatable, Sendable {
    /// conversation id → the outgoing message stored for it.
    public let messageIDs: [String: String]
    /// The conversation ids whose send failed; every other chat was still attempted.
    public let failedConversationIDs: Set<String>
    /// True when My story was asked for and its post failed.
    public let storyFailed: Bool

    public init(messageIDs: [String: String], failedConversationIDs: Set<String>, storyFailed: Bool) {
        self.messageIDs = messageIDs
        self.failedConversationIDs = failedConversationIDs
        self.storyFailed = storyFailed
    }
}

/// MSGR-31.14-IOS: the camera's review-and-send — the ONE send pipeline for a capture going to several chats and / or
/// My story. View once (MSGR-31.15-IOS) and HD (MSGR-31.6-IOS) route through it; neither adds a second path.
///
/// In order:
/// 1. the metadata strip and the seal, no request yet (`sealMedia`, the MSGR-5.5-IOS / MSGR-23.9-IOS front half:
///    photos re-encoded by `ImageMetadataStripper` with no metadata dictionary at the standard 2048 px; videos
///    re-muxed by `VideoMetadataStripper` with no metadata item and no QuickTime location, fitted within the standard
///    1280 × 720, their measured length on the pointer; the sealed-size cap; a fresh key and nonce). Bytes that cannot
///    be stripped throw here, before any row;
/// 2. for every picked chat, in order, a pending outgoing attachment row (its own local re-sealed copy) — so all of
///    them move to the top of the chat list with the sending tick (`ChatListTick.sending`) together, BEFORE the
///    upload: should the ONE upload then fail (offline, a relay error), every picked chat keeps its message pending —
///    the usual retry state — with the capture in its local copy, and the failure is thrown (never dropped);
/// 3. ONE encrypted upload (`uploadSealed`), whose id is recorded on every row;
/// 4. chat by chat, a separate end-to-end encrypted `attachment` document carrying the SAME pointer and the caption —
///    `submit` for a 1:1 chat, `submitGroup` for a group, stored `sent` at once for Note to Self — then `markSent`. One
///    chat's failure leaves ITS row pending and never stops the others;
/// 5. My story: ONE `ContentDocument.Story(attachment:caption:)` around the same pointer through `postStory` to the
///    current audience (MSGR-23.9-IOS) — never a second upload.
///
/// View once (MSGR-31.15-IOS) is the source's `viewOnce` flag on this same path, never a second one: every pointer
/// says view once (the receiver opens it once through MSGR-5.5-IOS's view-once path), and the sender keeps NO local
/// copy — its rows read "View-once photo · sent" (`consumed`), as `sendAttachment` does. A view-once capture is never
/// a story: asking for both is `.invalidStory` before any row or request, whatever the caller.
///
/// HD (MSGR-31.6-IOS) is `hd` on this same path, never a second one: it only sizes step 1. On, a photo keeps its
/// original resolution (still re-encoded from the decoded pixels with no metadata dictionary) and a clip is re-muxed
/// passthrough at its recorded size (still with no metadata item and no location atom; an input over the cap is
/// refused before the re-mux); off, both get the standard size above. Everything after the seal is unchanged. `hd`
/// deliberately has no default, so no caller can quietly send the standard size.
///
/// Plaintext temp files and the outbox ciphertext are deleted on every path. Nothing logs.
public extension MessageSender {
    @discardableResult
    // swiftlint:disable:next function_parameter_count
    func sendCaptureToMany(
        _ source: OutgoingAttachmentSource,
        caption: String?,
        conversationIDs: [String],
        myStory: Bool,
        hd: Bool,
        groups: GroupStore?,
        onPostedVideo: PostedStoryVideo? = nil
    ) async throws(MessageSendFailure) -> CaptureSendOutcome {
        if source.viewOnce, myStory {
            throw .invalidStory
        }
        let local = try localAddress()
        let trimmed = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed?.isEmpty == false ? trimmed : nil
        var seen = Set<String>()
        let chats = conversationIDs.filter { seen.insert($0).inserted }
        let audience = myStory ? try storage { try messages.storyAudience(excludingAci: local.name) } : []
        guard !chats.isEmpty || !audience.isEmpty else {
            if myStory {
                try await retainLocalOnlyVideo(source, standardSize: !hd, onPostedVideo: onPostedVideo)
            }
            return CaptureSendOutcome(messageIDs: [:], failedConversationIDs: [], storyFailed: false)
        }
        var temporaries: [URL] = []
        defer { Self.removeTemporaries(temporaries) }
        let media = try await sealMedia(
            source, standardVideoSize: !hd, originalImageSize: hd, temporaries: &temporaries
        )

        var sent: [String: String] = [:]
        var failed: Set<String> = []
        // Every picked chat's pending row first — before the upload, so they all move to the top of the chat list with
        // the sending tick at once and keep the message in its retry state should the upload fail.
        var pendings: [(conversationID: String, capture: PendingCapture)] = []
        for conversationID in chats {
            do throws(MessageSendFailure) {
                let pending = try storeCaptureRow(media, body: body, in: conversationID, groups: groups)
                sent[conversationID] = pending.messageID
                pendings.append((conversationID, pending))
            } catch {
                failed.insert(conversationID)
            }
        }
        let file = try await media.file(attachmentId: uploadSealed(media.sealed, from: media.outbox).attachmentId)
        for (conversationID, pending) in pendings {
            do throws(MessageSendFailure) {
                try await submitCapture(pending, file: file, groups: groups)
            } catch {
                failed.insert(conversationID)
            }
        }
        let storyFailed = if myStory {
            await !postCaptureStory(file, media: media, caption: body, to: audience, onPostedVideo: onPostedVideo)
        } else {
            false
        }
        return CaptureSendOutcome(messageIDs: sent, failedConversationIDs: failed, storyFailed: storyFailed)
    }
}

extension MessageSender {
    /// One chat's stored half of a capture send: where it goes, the pending row and what its document carries.
    private struct PendingCapture {
        let messageID: String
        let timestamp: Int64
        let body: String?
        let timer: Int?
        let group: GroupRecord?
        /// The peer of a 1:1 chat; nil for a group and for Note to Self (nothing is submitted).
        let recipient: String?
    }

    /// The recipient is resolved first (an unknown chat writes nothing), then the pending row is stored with its own
    /// local re-sealed copy of the capture — before the upload, so its object-store id is not known yet. A view-once
    /// capture keeps no copy: its row is `consumed` from the start (MSGR-31.15-IOS).
    private func storeCaptureRow(
        _ media: SealedMedia,
        body: String?,
        in conversationID: String,
        groups: GroupStore?
    ) throws(MessageSendFailure) -> PendingCapture {
        var group: GroupRecord?
        if let groups {
            group = try storage { try groups.group(conversationID: conversationID) }
        }
        var recipient: String?
        if group == nil, try !storage({ try messages.isNoteToSelf(conversationID: conversationID) }) {
            recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        }
        // MSGR-11.223-IOS review nit, declined: each picked chat re-seals its OWN copy on purpose. The row owns that
        // file under its own per-file key, and a failed insert, an expiry, Delete for me and the orphan sweep each
        // delete exactly one row's file; one shared copy would make deleting a chat's message remove the others'.
        let localCopy = media.viewOnce ? nil : keepLocalCopy(of: media.prepared.content)
        let timer = try storage { try messages.timerSeconds(conversationID: conversationID) }
        let timestamp = nextTimestamp()
        // No object-store id until the upload answers (`setUploadedRemoteID` records it).
        var row = Self.row(for: media.file(attachmentId: ""), local: localCopy)
        row.remoteID = nil
        let id: String
        do {
            id = try storage {
                try messages.insertOutgoingAttachment(
                    conversationID: conversationID, body: body, attachments: [row], timestamp: timestamp
                )
            }
        } catch {
            if let localCopy {
                try? attachmentStore.delete(fileID: localCopy.fileID)
            }
            throw error
        }
        return PendingCapture(
            messageID: id, timestamp: timestamp, body: body, timer: timer, group: group, recipient: recipient
        )
    }

    /// The chat's row records the upload's id, then its separately encrypted message (`submitGroup` for a group,
    /// `submit` for a 1:1 chat, nothing for Note to Self) goes out, then `sent`. A throw leaves the row pending.
    private func submitCapture(
        _ pending: PendingCapture,
        file: ContentDocument.Attachment,
        groups: GroupStore?
    ) async throws(MessageSendFailure) {
        try storage {
            try messages.setUploadedRemoteID(messageID: pending.messageID, position: 0, remoteID: file.attachmentId)
        }
        // MSGR-6.12-IOS: a group's copy names its group (`groupId`), which a receiver requires before filing it there.
        let document = ContentDocument.attachment(
            timestamp: pending.timestamp, body: pending.body, attachments: [file], expireTimerSeconds: pending.timer,
            groupId: pending.group?.id.lowercased()
        )
        if let group = pending.group, let groups {
            try await submitGroup(
                document, timestamp: pending.timestamp, record: group, groups: groups, keys: .distribute
            )
        } else if let recipient = pending.recipient {
            try await submit(document, timestamp: pending.timestamp, to: recipient)
        }
        try storage { try messages.markSent(messageID: pending.messageID) }
    }

    /// The My story leg: the same pointer wrapped in one story document (the caption only when it fits a story, a
    /// video only within the story length), posted through the MSGR-23.9-IOS story send path. A local-only video
    /// succeeds when its playable copy is saved. Once the relay accepts a post, a local playback failure cannot retry
    /// it.
    private func postCaptureStory(
        _ file: ContentDocument.Attachment,
        media: SealedMedia,
        caption: String?,
        to audience: [String],
        onPostedVideo: PostedStoryVideo?
    ) async -> Bool {
        let isVideo = file.contentType.lowercased().hasPrefix("video/")
        guard !audience.isEmpty || (isVideo && onPostedVideo != nil) else { return true }
        if let caption, caption.count > StoryRules.maxCaptionLength {
            return false
        }
        if isVideo {
            guard let length = file.duration, StoryRules.isAcceptedVideo(milliseconds: length) else {
                return false
            }
        }
        guard let story = ContentDocument.Story(
            timestamp: nextTimestamp(), attachment: file, caption: caption, groupId: nil
        ) else { return false }
        do {
            try await postStory(story, to: audience)
        } catch {
            return false
        }
        let saved = await Self.reportPostedVideo(
            media.prepared.content, type: file.contentType, localOnly: audience.isEmpty, to: onPostedVideo
        )
        return !audience.isEmpty || saved
    }
}
