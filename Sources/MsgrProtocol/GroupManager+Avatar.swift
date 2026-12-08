import Foundation
import MsgrAPI
import MsgrStorage

/// What one group-photo pass did (MSGR-6.16-IOS). Each failure is its own case, so a failed download or a blob that
/// does not open can never read as a removal.
enum GroupAvatarOutcome: Equatable, Sendable {
    /// The stored photo already came from this attachment id (or there was none and still is): no request.
    case unchanged
    /// A new photo was downloaded, opened and stored.
    case stored
    /// The state names no photo any more: the stored one was cleared, so every surface shows the initials.
    case cleared
    /// The download-url route or the object-store GET failed: the previous photo stays, retried next refresh.
    case downloadFailed
    /// The blob did not open under the derived key (altered, truncated, or another key / id): the previous photo stays.
    case undecryptable
    /// The encrypted database could not be read or written: nothing changed.
    case storageFailed
}

/// The group photo step of `GroupManager.refresh` (MSGR-6.16-IOS), modeled on `ProfileRefresher`'s avatar step.
///
/// - Runs only after the server's state opened under the group key (a state that did not open touches nothing).
/// - The state's `avatarAttachmentId` equal to the stored photo's id costs no request (`groups.avatar_loaded_id`, an
///   equality token); a new id is fetched (`GET /attachments/{id}/download-url`, then the presigned GET with no
///   Authorization header), opened with `GroupAvatarCipher` (the AEAD tags are its integrity check) and stored.
/// - No id: the photo was removed on some client, so the stored one is cleared.
/// - A failed download or a blob that does not open keeps the previous photo and its id, so the next refresh retries.
/// - Nothing here logs; no failure reaches `refresh`'s caller.
extension GroupManager {
    /// `refresh`'s hook: the photo step for `record` (just saved) when `state` — the server's `stateCiphertext` —
    /// opens under its key; a group without a key, or a state that does not open, touches nothing.
    @discardableResult
    func refreshAvatar(of record: GroupRecord, state: Data) async -> GroupAvatarOutcome {
        guard let key = record.key, let opened = try? GroupStateCipher.open(state, key: key) else { return .unchanged }
        return await refreshAvatar(groupID: record.id, key: key, attachmentId: opened.avatarAttachmentId)
    }

    @discardableResult
    func refreshAvatar(groupID: String, key: Data, attachmentId: String?) async -> GroupAvatarOutcome {
        let stored: GroupAvatar?
        do throws(MsgrStorageError) {
            stored = try groups.avatar(groupID: groupID)
        } catch {
            return .storageFailed
        }
        guard let attachmentId else {
            guard stored != nil else { return .unchanged }
            return (try? groups.clearAvatar(groupID: groupID)) == nil ? .storageFailed : .cleared
        }
        if stored?.attachmentId == attachmentId {
            return .unchanged
        }
        guard GroupAvatarCipher.isLowercaseUUID(attachmentId) else { return .undecryptable }
        let blob: Data
        do throws(MsgrAPIError) {
            let location = try await client.attachmentDownloadURL(attachmentId: attachmentId)
            blob = try await client.downloadAvatar(from: location)
        } catch {
            return .downloadFailed
        }
        guard let jpeg = try? GroupAvatarCipher.openAvatar(blob, groupKey: key, attachmentId: attachmentId) else {
            return .undecryptable
        }
        do throws(MsgrStorageError) {
            try groups.setAvatar(groupID: groupID, jpeg: jpeg, attachmentId: attachmentId)
        } catch {
            return .storageFailed
        }
        return .stored
    }
}
