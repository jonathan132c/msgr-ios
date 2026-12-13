import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// What a decrypted 1:1 content document means for storage. Kept apart from `EnvelopeProcessor` so the actor stays
/// within the type and file length limits; pure mapping, no I/O.
extension EnvelopeProcessor {
    /// What `document` means for storage; an unsupported document without a timestamp of its own takes the envelope's.
    /// MSGR-23.6-IOS: a text's `storyContext` and a `story: true` reaction are kept only when they name THIS account
    /// (`localAci`) as the story's author — a reply is private to the author, so anything else is a plain text and a
    /// message reaction (which then names no message here and is only recorded).
    static func content(
        _ document: ContentDocument,
        envelope: IncomingEnvelope,
        localAci: String? = nil
    ) -> IncomingContent {
        if let interaction = storyReaction(document, localAci: localAci) ?? interactionContent(document) {
            return interaction
        }
        return switch document {
        case let .text(timestamp, body, quote, profileKey, timer, preview, storyContext, blocks):
            .text(
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
                profileKey: profileKey,
                expireTimerSeconds: timer,
                linkPreview: incomingLinkPreview(preview, body: body),
                story: ownStory(storyContext, localAci: localAci),
                blockScreenshotters: blocks
            )
        case .attachment(_, _, _, _, .some):
            // MSGR-6.12-IOS: an attachment naming a group belongs to that group's fan-out; it is never filed in a 1:1
            // conversation (the group typing rule), so 1:1 it is Unsupported.
            .unsupported(timestamp: envelope.timestamp)
        case let .attachment(timestamp, body, attachments, timer, nil):
            .attachment(
                timestamp: timestamp,
                body: body,
                attachments: attachments.map(pendingAttachment),
                expireTimerSeconds: timer
            )
        case let .timerUpdate(timestamp, seconds):
            .timerUpdate(timestamp: timestamp, expireTimerSeconds: seconds)
        case let .receipt(type, timestamps):
            .receipt(type, timestamps: timestamps)
        case let .typing(action, _, _):
            // Unreached for a typing document (`directTyping` routes it, MSGR-22.4-IOS); kept total.
            .typing(started: action == .started)
        case let .groupKey(groupID, key, revision):
            .groupKey(groupID: groupID, key: key, revision: revision)
        case let .unsupported(timestamp):
            .unsupported(timestamp: timestamp ?? envelope.timestamp)
        default:
            // `senderKeyDistribution`, reached only when `receiveSenderKey` refused it, and a `sentSync` outside an
            // own-device `sync` envelope (MSGR-7.3-IOS): kept as Unsupported, never dropped (the interaction kinds
            // returned above).
            .unsupported(timestamp: envelope.timestamp)
        }
    }

    /// What an own-device `sync` envelope's document means for storage (MSGR-7.3-IOS): a `sentSync` wrapping a text
    /// is this account's own outgoing row; nil for anything else, which is only recorded. The caller has already
    /// checked the envelope came from this account's own aci. The nested text's profile key is not learned: it is ours.
    /// MSGR-6.19-IOS: a group copy (`groupSentSync`) of a text is this account's outgoing row in that group
    /// (`sentGroupText`, stored only for a held group); a group copy of anything else is only recorded — it never
    /// reaches the 1:1 paths (here or `accountStateContent`).
    static func sentSyncContent(_ document: ContentDocument) -> IncomingContent? {
        if case let .groupSentSync(groupID, timestamp, inner) = document {
            guard case let .text(_, body, quote, _, timer, _, _, _) = inner else { return nil }
            return .sentGroupText(
                groupID: groupID,
                timestamp: timestamp,
                body: body,
                quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
                expireTimerSeconds: timer
            )
        }
        guard case let .sentSync(destinationAci, timestamp, inner) = document,
              case let .text(_, body, quote, _, timer, preview, _, _) = inner
        else { return nil }
        return .sentText(
            destinationAci: destinationAci,
            timestamp: timestamp,
            body: body,
            quote: quote.map { QuoteReference(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
            expireTimerSeconds: timer,
            // MSGR-5.13-IOS: the card without its thumbnail (the sending device keeps the image).
            linkPreview: incomingLinkPreview(preview?.withoutImage, body: body)
        )
    }

    /// A received card as storage keeps it (MSGR-5.13-IOS): only when its url is one of the body's links
    /// (`LinkPreviewRules.previewURLMatchesBody`) — otherwise it is dropped and the text is kept, like a malformed
    /// profile key. Its thumbnail becomes a `pending` file, downloaded after the ack like any attachment; nothing here
    /// or later contacts the linked site.
    static func incomingLinkPreview(_ preview: ContentDocument.LinkPreview?, body: String) -> NewLinkPreview? {
        guard let preview, LinkPreviewRules.previewURLMatchesBody(url: preview.url, body: body) else { return nil }
        return NewLinkPreview(
            url: preview.url,
            title: LinkPreviewRules.boundedTitle(preview.title),
            description: LinkPreviewRules.boundedDescription(preview.description),
            thumbnail: preview.image.map(pendingAttachment)
        )
    }

    /// A text's `storyContext` when it names this account's own story (MSGR-23.6-IOS); nil for any other author.
    private static func ownStory(_ context: ContentDocument.StoryContext?, localAci: String?) -> InteractionTarget? {
        guard let context, let localAci, context.authorAci == localAci.lowercased() else { return nil }
        return InteractionTarget(timestamp: context.timestamp, authorAci: context.authorAci)
    }

    /// A reaction to this account's story (MSGR-23.6-IOS): `story: true`, not a removal, its target authored by
    /// `localAci`; nil for anything else.
    private static func storyReaction(_ document: ContentDocument, localAci: String?) -> IncomingContent? {
        guard case let .reaction(timestamp, target, emoji, false, true) = document,
              let localAci, target.authorAci.lowercased() == localAci.lowercased()
        else { return nil }
        return .storyReaction(
            story: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci.lowercased()),
            emoji: emoji,
            timestamp: timestamp
        )
    }

    /// A reaction, edit or pin (MSGR-5.7-IOS) as storage applies it; nil for every other kind.
    private static func interactionContent(_ document: ContentDocument) -> IncomingContent? {
        switch document {
        case let .reaction(timestamp, target, emoji, remove, _):
            .reaction(
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                emoji: emoji,
                remove: remove,
                timestamp: timestamp
            )
        case let .edit(timestamp, targetTimestamp, body):
            .edit(targetTimestamp: targetTimestamp, body: body, timestamp: timestamp)
        case let .pin(timestamp, target, unpin):
            .pin(
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                unpin: unpin,
                timestamp: timestamp
            )
        default:
            nil
        }
    }

    /// One received attachment as a `pending` row: downloaded only after the ack (`AttachmentDownloader`).
    static func pendingAttachment(_ file: ContentDocument.Attachment) -> NewAttachment {
        NewAttachment(
            remoteID: file.attachmentId,
            contentType: file.contentType,
            fileName: file.fileName,
            size: file.size,
            durationMs: file.duration,
            width: file.width,
            height: file.height,
            viewOnce: file.viewOnce,
            digest: file.digest,
            transportKey: file.key,
            transportNonce: file.nonce,
            state: .pending,
            expireAfterSendSeconds: file.expireAfterSendSeconds
        )
    }
}
