import MsgrProtocol
import MsgrStorage

/// The live `AttachmentFileRemoving` (MSGR-5.5-IOS): deletes an expired disappearing message's sealed files from the
/// encrypted attachment store. `MessageStore.deleteExpired` hands it the file ids it read before its delete committed;
/// a file already gone is not an error (`EncryptedAttachmentStore.delete` succeeds on it), and one that cannot be
/// deleted now has no row left naming it, so there is nothing to retry. Nothing here logs.
struct EncryptedAttachmentFileRemover: AttachmentFileRemoving {
    let store: EncryptedAttachmentStore

    func removeAttachmentFiles(messageID _: String, fileIDs: [String]) {
        for fileID in fileIDs {
            try? store.delete(fileID: fileID)
        }
    }
}
