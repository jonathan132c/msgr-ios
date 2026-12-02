import Foundation
import MsgrProtocol
import MsgrStorage

/// The live `AttachmentFileRemoving` (MSGR-5.5-IOS): deletes an expired disappearing message's sealed files from the
/// encrypted attachment store. `MessageStore.deleteExpired` hands it the file ids it read before its delete committed;
/// a file already gone is not an error (`EncryptedAttachmentStore.delete` succeeds on it). One that cannot be deleted
/// then has no row left naming it, so it is retried by `removeOrphans` (MSGR-11.25-IOS) at the next cold launch.
/// Nothing here logs.
struct EncryptedAttachmentFileRemover: AttachmentFileRemoving {
    /// How long an unreferenced file must have gone unmodified before `removeOrphans` deletes it: far longer than any
    /// ingest or local-copy write takes between creating its file and committing the row that names it.
    static let orphanGrace: TimeInterval = 60 * 60

    let store: EncryptedAttachmentStore

    func removeAttachmentFiles(messageID _: String, fileIDs: [String]) {
        for fileID in fileIDs {
            try? store.delete(fileID: fileID)
        }
    }

    /// The orphan sweep: deletes every sealed file in the store that no `attachments` row of `database` names (nor a
    /// story, nor — MSGR-28.4-IOS — a pending share the share extension handed over) and that was last modified more
    /// than `orphanGrace` before `now` — the files an earlier `removeAttachmentFiles` could not delete, and an image a
    /// share extension killed mid-share sealed without a row. The disk is listed FIRST and the referenced ids read
    /// SECOND, so a file whose row commits in between is still kept; a failed read deletes nothing. Returns the ids it
    /// deleted.
    @discardableResult
    func removeOrphans(in database: MsgrDatabase, now: Date) -> [String] {
        let candidates = store.sealedFileIDs(modifiedBefore: now.addingTimeInterval(-Self.orphanGrace))
        guard !candidates.isEmpty,
              let messages = try? MessageStore(database: database).referencedLocalFileIDs(),
              let stories = try? StoryStore(database: database).referencedLocalFileIDs(),
              let shares = try? PendingShareStore(database: database).referencedLocalFileIDs()
        else { return [] }
        let referenced = messages.union(stories).union(shares)
        let orphans = candidates.filter { !referenced.contains($0) }
        return orphans.filter { (try? store.delete(fileID: $0)) != nil }
    }
}
