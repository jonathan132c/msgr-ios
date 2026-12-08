import Foundation
import MsgrStorage

/// MSGR-6.12-IOS (Jira MSGR-640): a file sent from a group conversation's composer — the MSGR-5.5-IOS attachment path
/// with the MSGR-6.3-IOS group tail, never a second pipeline.
///
/// In order: the group is resolved first (an unknown conversation sends and stores nothing); without a confirmed
/// roster a group whose sender key still has to be distributed fails with `.network` before any upload (the
/// `sendGroupText` rule); then `storeOutgoingAttachment` — metadata strip, the sealed-size cap, ONE upload, the
/// pending row with the sender's local copy — and ONE attachment document carrying the group's id as `groupId`
/// (docs/content-schema.md "Group messages"), group-encrypted once through `submitGroup` (`.distribute`, one
/// `PUT /groups/{id}/messages` of `ciphertext` items, one 409 / 410 retry); then `sent`. A failure after the row was
/// stored leaves it pending. No 1:1 envelope carries the attachment, and nothing logs. MSGR-6.19-IOS: once `sent`, the
/// account's other devices get their best-effort `groupSentSync` copy (MessageSender+GroupSync.swift) — except for a
/// view-once attachment, whose key never goes to the own devices (MSGR-11.229-IOS).
public extension MessageSender {
    @discardableResult
    func sendGroupAttachment(
        conversationID: String,
        body: String? = nil,
        source: OutgoingAttachmentSource,
        groups: GroupStore,
        rosterConfirmed: Bool = true
    ) async throws(MessageSendFailure) -> String {
        _ = try localAddress()
        guard let record = try storage({ try groups.group(conversationID: conversationID) }) else {
            throw .conversationNotFound
        }
        guard rosterConfirmed || record.senderKeyDistributed else { throw .network }
        let stored = try await storeOutgoingAttachment(
            conversationID: conversationID, body: body, source: source, groupId: record.id.lowercased()
        )
        try await submitGroup(
            stored.document, timestamp: stored.timestamp, record: record, groups: groups, keys: .distribute
        )
        try storage { try messages.markSent(messageID: stored.messageID) }
        // MSGR-6.19-IOS: the own other devices' copy, best effort; skipped for view-once (MSGR-11.229-IOS).
        await syncGroupSent(stored.document, groupID: record.id, timestamp: stored.timestamp)
        return stored.messageID
    }
}

public extension GroupManager {
    /// MSGR-6.12-IOS: the shell's group attachment send (a composer photo or file, a share-inbox image) to the group
    /// conversation `conversationID`, after taking the roster from the server for the reasons `sendText` gives — the
    /// same refresh, and the same `.network` refusal when it cannot be fetched while the sender key still has to be
    /// distributed (`MessageSender.sendGroupAttachment`'s `rosterConfirmed`). Returns the message id.
    @discardableResult
    func sendAttachment(
        conversationID: String,
        body: String? = nil,
        source: OutgoingAttachmentSource
    ) async throws(MessageSendFailure) -> String {
        let stored: GroupRecord?
        do throws(MsgrStorageError) {
            stored = try groups.group(conversationID: conversationID)
        } catch {
            throw .storage
        }
        guard let stored else { throw .conversationNotFound }
        let refreshed = try? await refresh(groupID: stored.id)
        return try await sender.sendGroupAttachment(
            conversationID: conversationID,
            body: body,
            source: source,
            groups: groups,
            rosterConfirmed: refreshed != nil
        )
    }
}
