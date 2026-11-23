import Foundation
import MsgrCore
import MsgrStorage

/// How many rows one restore imported.
struct BackupImportCounts {
    var conversations = 0
    var messages = 0
    var pointers = 0
}

extension BackupRestorer {
    /// Streams the staged lines into the store inside ONE transaction. A cancellation or a record that cannot be
    /// placed rolls everything back.
    func importStaged(
        _ staging: URL, summary: BackupArchiveSummary, localAci: String
    ) throws(BackupRestoreFailure) -> BackupImportCounts {
        let mapping = BackupRestoreMapping(localAci: localAci)
        var counts = BackupImportCounts()
        do {
            try MessageStore(database: database).importRestoredBackup(orderBase: summary.createdAt) { writer in
                try Self.forEachStagedLine(staging) { line in
                    guard !Task.isCancelled else { throw BackupRestoreFailure.cancelled }
                    guard let record = BackupArchiveRecord(line: line) else {
                        throw BackupRestoreFailure.invalidArchive
                    }
                    try mapping.write(record, to: writer, counts: &counts)
                }
            }
        } catch let failure as BackupRestoreFailure {
            throw failure
        } catch MsgrStorageError.corruptRecord {
            throw .invalidArchive
        } catch {
            throw Task.isCancelled ? .cancelled : .storeUnavailable
        }
        return counts
    }

    /// Calls `body` with every line of the staging file, reading 64 KiB at a time.
    static func forEachStagedLine(_ url: URL, _ body: (String) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var pending = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                guard let line = String(data: pending[start ..< newline], encoding: .utf8) else {
                    throw BackupRestoreFailure.invalidArchive
                }
                try body(line)
                start = pending.index(after: newline)
            }
            pending = Data(pending[start...])
        }
        guard pending.isEmpty else { throw BackupRestoreFailure.invalidArchive }
    }
}

/// Maps the archive's cross-client records (docs/secure-backups.md "Archive") onto the store's restore types.
///
/// - `kind` `self` is the note-to-self conversation; `direct` keeps its `peerAci`, `group` its `groupId`; an empty
///   title is untitled.
/// - A message whose `senderAci` is `localAci` is OUTGOING (status `sending` / `failed` → pending, else as archived);
///   any other is incoming from that aci (`read` stays read, anything else is delivered). A quote, reaction or pin that
///   names `localAci` names this account's own message.
/// - A message carrying a timer (archived only when it is a day or longer) disappears `timer` after its timestamp once
///   it was sent or read; an unread incoming one starts counting when it is read, as on receipt.
/// - Attachment pointers become `pending` file rows holding the pointer's id, key, base nonce and digest.
struct BackupRestoreMapping {
    let localAci: String

    func write(_ record: BackupArchiveRecord, to writer: BackupImportWriter, counts: inout BackupImportCounts) throws {
        switch record {
        case .header:
            throw BackupRestoreFailure.invalidArchive
        case let .conversation(conversation):
            try writer.conversation(restored(conversation))
            counts.conversations += 1
        case let .message(message):
            let restored = restored(message)
            try writer.message(restored)
            counts.messages += 1
            counts.pointers += restored.attachments.count
        case let .reaction(reaction):
            try writer.reaction(
                to: target(reaction.conversationId, reaction.targetTimestamp, reaction.targetAuthorAci),
                authorAci: reaction.authorAci,
                emoji: reaction.emoji
            )
        case let .pin(pin):
            try writer.pin(target(pin.conversationId, pin.targetTimestamp, pin.targetAuthorAci))
        }
    }

    func restored(_ record: BackupArchiveRecord.Conversation) -> RestoredConversation {
        let kind: ConversationKind = switch record.kind {
        case "group": .group
        case "self": .noteToSelf
        default: .direct
        }
        return RestoredConversation(
            id: record.id,
            kind: kind,
            peerAci: kind == .direct ? record.peerAci : nil,
            groupId: kind == .group ? record.groupId : nil,
            title: record.title.isEmpty ? nil : record.title,
            pinned: record.pinned,
            muted: record.muted,
            timerSeconds: record.timerSeconds
        )
    }

    func restored(_ record: BackupArchiveRecord.Message) -> RestoredMessage {
        let own = isLocal(record.senderAci)
        let status: MessageStatus? = if own {
            MessageStatus(rawValue: record.status)
        } else {
            record.status == "read" ? .read : .delivered
        }
        let timer = record.expireTimerSeconds.flatMap { $0 > 0 ? $0 : nil }
        let counting = own || status == .read
        return RestoredMessage(
            conversationID: record.conversationId,
            senderAci: own ? nil : record.senderAci,
            direction: own ? .outgoing : .incoming,
            timestamp: record.timestamp,
            body: record.body,
            quoteTimestamp: record.quote?.timestamp,
            quoteAuthorAci: record.quote.flatMap { isLocal($0.authorAci) ? nil : $0.authorAci },
            quoteText: record.quote?.text,
            status: status,
            expireTimerSeconds: timer,
            expiresAt: timer.flatMap { counting ? record.timestamp + Int64($0) * 1000 : nil },
            attachments: record.attachments.map { pointer in
                NewAttachment(
                    remoteID: pointer.attachmentId,
                    contentType: pointer.contentType,
                    fileName: pointer.fileName,
                    size: pointer.size,
                    durationMs: pointer.duration,
                    width: pointer.width,
                    height: pointer.height,
                    viewOnce: pointer.viewOnce,
                    digest: pointer.digest,
                    transportKey: pointer.key,
                    transportNonce: pointer.nonce,
                    state: .pending
                )
            }
        )
    }

    private func target(_ conversationID: String, _ timestamp: Int64, _ author: String) -> RestoredTarget {
        RestoredTarget(conversationID: conversationID, timestamp: timestamp, authorAci: isLocal(author) ? nil : author)
    }

    private func isLocal(_ aci: String) -> Bool {
        aci.lowercased() == localAci
    }
}
