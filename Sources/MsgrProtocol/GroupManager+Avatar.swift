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
    /// The download-url route or the object-store GET failed: the previous photo stays, retried after a backoff.
    case downloadFailed
    /// The blob did not open under the derived key (altered, truncated, or another key / id): the previous photo stays.
    case undecryptable
    /// The blob (or the photo it opened to) passed `GroupAvatarCipher`'s cap: refused, the previous photo stays.
    case tooLarge
    /// This id failed recently and its backoff has not elapsed: no request, the previous photo stays.
    case backingOff
    /// The encrypted database could not be read or written: nothing changed.
    case storageFailed
}

/// What `refresh` hands the photo pass: the group key and the photo id of a state that opened under it.
struct GroupAvatarRequest: Sendable {
    let key: Data
    let attachmentId: String?
}

/// A photo id whose last pass failed (download, blob or cap): not tried again before `retryAt`.
struct GroupAvatarBackoff: Equatable, Sendable {
    let attachmentId: String
    let failures: Int
    let retryAt: Date
}

/// The group photo step of `GroupManager.refresh` (MSGR-6.16-IOS), modeled on `ProfileRefresher`'s avatar step.
///
/// - Runs only after the server's state opened under the group key (a state that did not open touches nothing), and
///   off `refresh`'s path: `refresh` schedules it and returns, so no send waits on a download; only Group info's open
///   (`refreshSettlingAvatar`) waits for it, because it reads its snapshot once. At most one pass runs per group; a
///   refresh while one runs schedules nothing (the next refresh sees the result).
/// - The state's `avatarAttachmentId` equal to the stored photo's id costs no request and no BLOB read
///   (`groups.avatar_loaded_id`, an equality token); a new id is fetched (`GET /attachments/{id}/download-url`, then
///   the presigned GET with no Authorization header, holding at most `GroupAvatarCipher.maxBlobLength`), opened with
///   `GroupAvatarCipher` (the AEAD tags are its integrity check) and stored only when within `maxJPEGLength`.
/// - No id: the photo was removed on some client, so the stored one is cleared.
/// - A failed download, a blob that does not open or one over the cap keeps the previous photo and its id, and that id
///   is not tried again before a backoff (`avatarRetryBase` doubling to `avatarRetryCap`, in memory) has elapsed.
/// - Nothing here logs; no failure reaches `refresh`'s caller.
extension GroupManager {
    /// The first retry delay after a failed photo pass; each further failure of the same id doubles it.
    static let avatarRetryBase: TimeInterval = 60
    /// The longest retry delay.
    static let avatarRetryCap: TimeInterval = 6 * 60 * 60

    /// Starts the photo pass for `groupID` unless one is already running; returns the running pass.
    @discardableResult
    func scheduleAvatar(groupID: String, _ request: GroupAvatarRequest) -> Task<GroupAvatarOutcome, Never> {
        let id = groupID.lowercased()
        if let running = avatarTasks[id] {
            return running
        }
        let task = Task {
            await self.runAvatar(groupID: id, request)
        }
        avatarTasks[id] = task
        return task
    }

    /// `refresh`, then the photo pass it scheduled for `groupID`, so a read right after it carries the photo the state
    /// names (Group info's open: it reads its snapshot once and never observes the photo token). The wait is bounded
    /// by the pass itself: the download is capped at `GroupAvatarCipher.maxBlobLength` and every failure is an outcome,
    /// never a throw. Sends keep calling `refresh`, which never waits for a download.
    @discardableResult
    public func refreshSettlingAvatar(groupID: String) async throws(GroupFailure) -> GroupRecord {
        let refreshed = try await refresh(groupID: groupID)
        if let pass = avatarTasks[refreshed.id.lowercased()] {
            _ = await pass.value
        }
        return refreshed
    }

    /// Waits for every photo pass running now (tests, and anything that must observe the stored photo).
    func settleAvatars() async {
        for task in Array(avatarTasks.values) {
            _ = await task.value
        }
    }

    private func runAvatar(groupID: String, _ request: GroupAvatarRequest) async -> GroupAvatarOutcome {
        let outcome = await refreshAvatar(groupID: groupID, key: request.key, attachmentId: request.attachmentId)
        avatarTasks[groupID] = nil
        return outcome
    }

    @discardableResult
    func refreshAvatar(groupID: String, key: Data, attachmentId: String?) async -> GroupAvatarOutcome {
        let id = groupID.lowercased()
        let storedId: String?
        do throws(MsgrStorageError) {
            storedId = try groups.avatarLoadedID(groupID: id)
        } catch {
            return .storageFailed
        }
        guard let attachmentId else {
            avatarBackoff[id] = nil
            guard storedId != nil else { return .unchanged }
            return (try? groups.clearAvatar(groupID: id)) == nil ? .storageFailed : .cleared
        }
        if storedId == attachmentId {
            avatarBackoff[id] = nil
            return .unchanged
        }
        if let backoff = avatarBackoff[id], backoff.attachmentId == attachmentId, clock.now() < backoff.retryAt {
            return .backingOff
        }
        let outcome = await fetchAvatar(groupID: id, key: key, attachmentId: attachmentId)
        switch outcome {
        case .downloadFailed, .undecryptable, .tooLarge:
            recordAvatarFailure(groupID: id, attachmentId: attachmentId)
        case .stored:
            avatarBackoff[id] = nil
        case .unchanged, .cleared, .backingOff, .storageFailed:
            break
        }
        return outcome
    }

    /// Downloads, opens and stores the photo `attachmentId` names.
    private func fetchAvatar(groupID: String, key: Data, attachmentId: String) async -> GroupAvatarOutcome {
        guard GroupAvatarCipher.isLowercaseUUID(attachmentId) else { return .undecryptable }
        let blob: Data
        do throws(MsgrAPIError) {
            let location = try await client.attachmentDownloadURL(attachmentId: attachmentId)
            blob = try await client.downloadAvatar(from: location, maxBytes: GroupAvatarCipher.maxBlobLength)
        } catch {
            if case let .transport(reason) = error, reason.code == .dataLengthExceedsMaximum {
                return .tooLarge
            }
            return .downloadFailed
        }
        guard blob.count <= GroupAvatarCipher.maxBlobLength else { return .tooLarge }
        guard let jpeg = try? GroupAvatarCipher.openAvatar(blob, groupKey: key, attachmentId: attachmentId) else {
            return .undecryptable
        }
        guard jpeg.count <= GroupAvatarCipher.maxJPEGLength else { return .tooLarge }
        do throws(MsgrStorageError) {
            try groups.setAvatar(groupID: groupID, jpeg: jpeg, attachmentId: attachmentId)
        } catch {
            return .storageFailed
        }
        return .stored
    }

    private func recordAvatarFailure(groupID: String, attachmentId: String) {
        let previous = avatarBackoff[groupID].flatMap { $0.attachmentId == attachmentId ? $0.failures : nil } ?? 0
        let failures = previous + 1
        let delay = min(Self.avatarRetryCap, Self.avatarRetryBase * pow(2, Double(min(failures - 1, 20))))
        avatarBackoff[groupID] = GroupAvatarBackoff(
            attachmentId: attachmentId,
            failures: failures,
            retryAt: clock.now().addingTimeInterval(delay)
        )
    }
}
