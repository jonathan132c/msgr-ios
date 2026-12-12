import Foundation
import MsgrProtocol

/// The 1:1 screenshot requirement (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy"): the contact profile's
/// Require screenshot blocking switch. A group's flag is the admins' PATCH instead (`setBlockScreenshotters`,
/// LiveConversationMessaging+Groups.swift), so a group conversation refuses this call.
extension LiveConversationMessaging {
    /// Stores this account's requirement of the peer and tells the peer's devices and this account's other devices
    /// (`MessageSender.sendScreenshotPolicy`). A send that fails after the local write throws, keeping the stored
    /// value.
    func setScreenshotRequirement(_ on: Bool, conversationID: String) async throws {
        let parts = try resolve()
        guard try parts.groups.group(conversationID: conversationID) == nil else {
            throw MessageSendFailure.conversationNotFound
        }
        try await parts.sender.sendScreenshotPolicy(conversationID: conversationID, on: on)
    }

    /// A member learns an admin's screenshot-requirement change (a group has no push for it) when the conversation
    /// opens: one `GroupManager.refresh` (GET /groups/{id}, decrypt, save) — at most once per
    /// `GroupOpenRefreshGate.staleAfter` per group, so opening and leaving a group repeatedly costs no request or
    /// write. Best effort: offline keeps the stored flag and the next open tries again.
    func refreshGroupOnOpen(conversationID: String) async {
        guard let parts = try? resolve(), let group = try? parts.groups.group(conversationID: conversationID) else {
            return
        }
        let now = ContinuousClock.now
        guard groupOpenRefresh.isDue(groupID: group.id, now: now) else { return }
        groupOpenRefresh.record(groupID: group.id, at: now) // before the await: a concurrent open is not due
        if await (try? parts.manager.refresh(groupID: group.id)) == nil {
            groupOpenRefresh.forget(groupID: group.id)
        }
    }
}

/// The last time opening each group's conversation refreshed it (MSGR-33.10-IOS), in memory only: the open refresh is
/// due again only once `staleAfter` has passed, like the profile refresher's `ifOlderThan`.
struct GroupOpenRefreshGate: Sendable {
    static let staleAfter: Duration = .seconds(60)
    private var refreshedAt: [String: ContinuousClock.Instant] = [:]

    func isDue(groupID: String, now: ContinuousClock.Instant) -> Bool {
        guard let last = refreshedAt[groupID] else { return true }
        return now - last >= Self.staleAfter
    }

    mutating func record(groupID: String, at now: ContinuousClock.Instant) {
        refreshedAt[groupID] = now
    }

    /// A failed refresh is not remembered, so the next open retries.
    mutating func forget(groupID: String) {
        refreshedAt[groupID] = nil
    }
}
