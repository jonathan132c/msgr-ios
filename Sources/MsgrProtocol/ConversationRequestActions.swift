import Foundation
import MsgrAPI
import MsgrStorage

/// The message-request and block actions (MSGR-5.7-IOS) over the server's block list (MSGR-2.5-SERVER) and the
/// encrypted store: Accept, Block, Unblock, Report and the launch reconcile.
///
/// Invariants:
/// - Block / Unblock change the local flag only AFTER the server answered 2xx (`PUT` / `DELETE
///   /accounts/blocks/{aci}`), so the local flags never claim a block the server does not hold, and the launch
///   reconcile (`GET /accounts/blocks`, server wins) never has to undo one.
/// - Report has no server route: it is the block `PUT`, then ONE local transaction that blocks, deletes the
///   conversation's messages and records `{aci, reportedAt}`. Nothing else leaves the device.
/// - Accept sends the delivery receipts held while the conversation was pending, derived from its unacknowledged rows.
/// - The aci never leaves this type except as the route's path segment; nothing here logs.
public struct ConversationRequestActions: Sendable {
    let client: MsgrClient
    let messages: MessageStore
    let conversations: ConversationStore
    let sender: MessageSender
    let clock: PreKeyClock

    public init(
        client: MsgrClient,
        messages: MessageStore,
        conversations: ConversationStore,
        sender: MessageSender,
        clock: PreKeyClock = .system
    ) {
        self.client = client
        self.messages = messages
        self.conversations = conversations
        self.sender = sender
        self.clock = clock
    }

    /// Accept: the request joins the chat list, then the held delivery receipts are sent. Returns how many receipts
    /// were submitted. The accept is committed before any receipt is sent: a receipt that fails is thrown with the
    /// chat already accepted, and its rows stay unacknowledged (status NULL) rather than being marked delivered.
    @discardableResult
    public func accept(conversationID: String) async throws(MessageSendFailure) -> Int {
        try storage { try conversations.acceptRequest(conversationID: conversationID) }
        return try await sender.sendHeldDeliveryReceipts(conversationID: conversationID)
    }

    /// Block: `PUT /accounts/blocks/{aci}`, then the local flag, then (MSGR-7.5-IOS) a `blockSync` to this account's
    /// other devices — only after the server's 2xx, and never failing the block.
    public func block(conversationID: String) async throws(MessageSendFailure) {
        try await setBlocked(true, conversationID: conversationID)
    }

    /// Unblock: `DELETE /accounts/blocks/{aci}`, then the local flag is cleared, then a `blockSync` (MSGR-7.5-IOS).
    public func unblock(conversationID: String) async throws(MessageSendFailure) {
        try await setBlocked(false, conversationID: conversationID)
    }

    private func setBlocked(_ blocked: Bool, conversationID: String) async throws(MessageSendFailure) {
        let aci = try storage { try messages.recipientAci(conversationID: conversationID) }
        try await network { () async throws(MsgrAPIError) in
            if blocked {
                try await client.block(aci: aci)
            } else {
                try await client.unblock(aci: aci)
            }
        }
        let timestamp = await sender.accountStateTimestamp()
        try storage { try conversations.setBlocked(blocked, conversationID: conversationID, at: timestamp) }
        await sender.syncAccountState(.blockSync(timestamp: timestamp, peerAci: aci.lowercased(), blocked: blocked))
    }

    /// Report: the block `PUT`, then — locally only — block, delete the conversation's messages and record the report.
    /// MSGR-7.5-IOS: the BLOCK is account-wide (the server holds it), so it is synced as a `blockSync`; the message
    /// wipe and the report are a local-only conversation deletion and are never synced.
    public func report(conversationID: String) async throws(MessageSendFailure) {
        let aci = try storage { try messages.recipientAci(conversationID: conversationID) }
        try await network { () async throws(MsgrAPIError) in try await client.block(aci: aci) }
        let reportedAt = Int64(clamping: clock.nowMilliseconds)
        // The deleted messages' stored attachment files (MSGR-5.5-IOS) go with them, through the store's remover.
        try storage {
            try conversations.report(
                conversationID: conversationID,
                reportedAt: reportedAt,
                attachmentFiles: messages.attachmentFiles
            )
        }
        let timestamp = await sender.accountStateTimestamp()
        try storage { try conversations.setBlocked(true, conversationID: conversationID, at: timestamp) }
        await sender.syncAccountState(.blockSync(timestamp: timestamp, peerAci: aci.lowercased(), blocked: true))
    }

    /// The launch reconcile: `GET /accounts/blocks`, then the local flags are made to match it (server wins).
    public func reconcileBlocks() async throws(MessageSendFailure) {
        let blocked = try await network { () async throws(MsgrAPIError) -> [String] in try await client.blockedAcis() }
        try storage { try conversations.reconcileBlocks(blocked) }
    }

    private func network<T>(_ body: () async throws(MsgrAPIError) -> T) async throws(MessageSendFailure) -> T {
        do throws(MsgrAPIError) {
            return try await body()
        } catch .missingCredential {
            throw .missingCredential
        } catch {
            throw .network
        }
    }

    private func storage<T>(_ body: () throws -> T) throws(MessageSendFailure) -> T {
        do {
            return try body()
        } catch MsgrStorageError.conversationNotFound {
            throw .conversationNotFound
        } catch {
            throw .storage
        }
    }
}
