import Foundation
import MsgrCore
import MsgrStorage

/// Why an archive could not be written. Payload-free.
public enum BackupArchiveError: Error, Equatable, Sendable {
    /// The encrypted store could not be read.
    case storeUnreadable
    /// gzip failed.
    case compressionFailed
    /// The sealed file could not be written (or the cipher refused its key / nonce).
    case sealFailed
    /// The writer's `shouldContinue` answered false at a page boundary (MSGR-11.169-IOS: the run was stopped or
    /// cancelled mid-build).
    case cancelled
}

/// Streams the secure-backup archive's lines out of the encrypted store (MSGR-9.4-IOS, docs/secure-backups.md).
///
/// Order: the header, every conversation, then per conversation its eligible messages a page at a time, each page
/// followed by its reactions, then the conversation's pins (only those whose message was archived). Each line is
/// handed to `emit` as it is built — no list of records is kept, so working memory is one page of rows.
///
/// What is archived is decided by `MessageStore+Backup`'s adapters (eligibility, the excluded-quote scrub, pointer
/// material); this type only reads those adapters, which never touch preferences, sessions, prekeys or keys.
public struct BackupArchiveWriter: Sendable {
    /// Replaces relay pointers with paid pointers for one page. An absent message entry means it has no files.
    public typealias AttachmentResolver = @Sendable ([String]) throws -> [String: [ContentDocument.Attachment]]

    /// Messages per page.
    public static let defaultPageSize = 500

    /// Asked before the archive starts and before every message page; false ends the write with `.cancelled`.
    public typealias Continuation = @Sendable () -> Bool

    private let store: MessageStore
    private let localAci: String
    private let pageSize: Int
    private let attachmentResolver: AttachmentResolver?
    private let shouldContinue: Continuation

    /// MSGR-11.169-IOS: `shouldContinue` lets a stopped or cancelled backup run end a long synchronous build at the
    /// next page boundary instead of waiting it out (the default never stops).
    public init(
        store: MessageStore,
        localAci: String,
        pageSize: Int = defaultPageSize,
        attachmentResolver: AttachmentResolver? = nil,
        shouldContinue: @escaping Continuation = { true }
    ) {
        self.store = store
        self.localAci = localAci.lowercased()
        self.pageSize = max(pageSize, 1)
        self.attachmentResolver = attachmentResolver
        self.shouldContinue = shouldContinue
    }

    /// Emits every line (each ending in `\n`) of the archive created at `createdAt` (ms) for `tier`. A store that
    /// cannot be read is `.storeUnreadable`; whatever `emit` throws passes through. `shouldContinue` answering false
    /// before the archive or before a message page is `.cancelled`.
    public func write(
        createdAt: Int64,
        tier: BackupTier,
        emit: (String) throws(BackupArchiveError) -> Void
    ) throws(BackupArchiveError) {
        try checkpoint()
        let conversations: [BackupConversationRow]
        do {
            conversations = try store.backupConversations()
        } catch {
            throw .storeUnreadable
        }
        try emit(BackupArchiveRecord.header(createdAt: createdAt, tier: tier).line + "\n")
        for conversation in conversations {
            try emit(BackupArchiveRecord.conversation(Self.record(conversation)).line + "\n")
        }
        for conversation in conversations {
            try writeMessages(of: conversation.id, emit)
            let pins: [BackupPinRow]
            do {
                pins = try store.backupPins(conversationID: conversation.id, localAci: localAci)
            } catch {
                throw .storeUnreadable
            }
            for pin in pins {
                let record = BackupArchiveRecord.pin(.init(
                    conversationId: pin.conversationID,
                    targetTimestamp: pin.targetTimestamp,
                    targetAuthorAci: pin.targetAuthorAci
                ))
                try emit(record.line + "\n")
            }
        }
    }

    private func writeMessages(
        of conversationID: String,
        _ emit: (String) throws(BackupArchiveError) -> Void
    ) throws(BackupArchiveError) {
        var cursor: BackupMessageCursor?
        repeat {
            try checkpoint()
            let page: [BackupMessageRow]
            let reactions: [BackupReactionRow]
            let attachments: [String: [ContentDocument.Attachment]]?
            do {
                page = try store.backupMessages(
                    conversationID: conversationID,
                    localAci: localAci,
                    after: cursor,
                    limit: pageSize
                )
                reactions = try store.backupReactions(messageIDs: page.map(\.messageID), localAci: localAci)
                if !page.isEmpty, let attachmentResolver {
                    attachments = try attachmentResolver(page.map(\.messageID))
                } else {
                    attachments = nil
                }
            } catch {
                throw .storeUnreadable
            }
            for message in page {
                let pointers = attachments.map { $0[message.messageID] ?? [] }
                try emit(BackupArchiveRecord.message(Self.record(message, attachments: pointers)).line + "\n")
            }
            for reaction in reactions {
                let record = BackupArchiveRecord.reaction(.init(
                    conversationId: reaction.conversationID,
                    targetTimestamp: reaction.targetTimestamp,
                    targetAuthorAci: reaction.targetAuthorAci,
                    authorAci: reaction.authorAci,
                    emoji: reaction.emoji
                ))
                try emit(record.line + "\n")
            }
            cursor = page.count < pageSize ? nil : page.last?.cursor
        } while cursor != nil
    }

    private func checkpoint() throws(BackupArchiveError) {
        guard shouldContinue() else { throw .cancelled }
    }

    static func record(_ row: BackupConversationRow) -> BackupArchiveRecord.Conversation {
        BackupArchiveRecord.Conversation(
            id: row.id,
            kind: row.kind,
            peerAci: row.peerAci,
            groupId: row.groupId,
            title: row.title,
            pinned: row.pinned,
            muted: false,
            timerSeconds: row.timerSeconds
        )
    }

    static func record(
        _ row: BackupMessageRow, attachments: [ContentDocument.Attachment]? = nil
    ) -> BackupArchiveRecord.Message {
        BackupArchiveRecord.Message(
            conversationId: row.conversationID,
            senderAci: row.senderAci,
            timestamp: row.timestamp,
            body: row.body,
            quote: row.quote.map { .init(timestamp: $0.timestamp, authorAci: $0.authorAci, text: $0.text) },
            status: row.status,
            expireTimerSeconds: row.expireTimerSeconds,
            attachments: attachments ?? row.attachments.map {
                ContentDocument.Attachment(
                    attachmentId: $0.attachmentId,
                    contentType: $0.contentType,
                    digest: $0.digest,
                    duration: $0.durationMs,
                    fileName: $0.fileName,
                    height: $0.height,
                    key: $0.key,
                    nonce: $0.nonce,
                    size: $0.size,
                    viewOnce: $0.viewOnce,
                    width: $0.width
                )
            }
        )
    }
}
