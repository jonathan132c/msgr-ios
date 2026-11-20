import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
import MsgrStorage

/// One change to the chat list's typing map (MSGR-22.4-IOS), applied only after its envelope committed.
struct TypingUpdate: Equatable, Sendable {
    let conversationID: String
    let aci: String
    let started: Bool
}

// MARK: - Typing routing (MSGR-22.4-IOS)

/// Where a decoded typing document goes. Kept apart so the actor's file stays within the length limit; the routing
/// reads run inside the envelope's one transaction, the map changes after it committed.
///
/// - Without `groupId` it is a 1:1 signal: the sender's direct conversation's map entry. With the shared `typing` state
///   installed (the app's live delivery) that map is the ONE typing state both the Chats tab and the conversation
///   screen read, so no stored `conversation_typing` row is written; only a processor without one (the Notification
///   Service Extension, a second process that cannot share the in-memory map) still writes it, as before.
/// - With `groupId` it goes to that group's entry — only for a group this device holds and a sender on its active
///   roster (`MessageStore.typingConversation`); an unknown `groupId` changes nothing. It is NEVER applied to a 1:1
///   conversation: no conversation-screen typing row, no direct map entry.
/// - Inside a sender-key group envelope (the group send path) the envelope's verified group is the group; a document
///   naming a different group is ignored.
extension EnvelopeProcessor {
    /// A typing document from a 1:1 (`prekey` / `ciphertext` / `typing`) envelope.
    func directTyping(
        _ action: TypingAction,
        documentGroup: String?,
        _ envelope: IncomingEnvelope,
        _ context: StoreContext
    ) throws(EnvelopeFailure) -> Decrypted {
        let started = action == .started
        let update = try typingUpdate(groupID: documentGroup, started: started, envelope, context)
        let storesRow = documentGroup == nil && typing == nil
        return .typing(update, content: storesRow ? .typing(started: started) : nil)
    }

    /// A typing document decrypted from a sender-key group envelope tagged `groupID`.
    func groupTyping(
        _ action: TypingAction,
        groupID: String,
        documentGroup: String?,
        _ envelope: IncomingEnvelope,
        _ context: StoreContext
    ) throws(EnvelopeFailure) -> Decrypted {
        let group = groupID.lowercased()
        guard documentGroup == nil || documentGroup == group else { return .typing(nil, content: nil) }
        return try .typing(typingUpdate(groupID: group, started: action == .started, envelope, context), content: nil)
    }

    /// Applies a typing document's storage half inside the envelope's transaction: without the shared state a 1:1
    /// signal's conversation typing row, otherwise only the guid.
    func applyTypingContent(
        _ content: IncomingContent?,
        envelope: IncomingEnvelope,
        receivedAt: Int64,
        context: StoreContext
    ) throws -> IncomingApplyOutcome {
        guard let content else {
            try messages.markProcessed(guid: envelope.guid, receivedAt: receivedAt, context: context)
            return .typingApplied
        }
        return try messages.apply(
            content,
            guid: envelope.guid,
            sourceAci: envelope.sourceAci,
            sourceDeviceId: envelope.sourceDeviceId,
            receivedAt: receivedAt,
            context: context
        )
    }

    /// After commit: a typing indicator's `update` moves the chat list's map; otherwise a message from the sender that
    /// landed in a conversation clears its typing entry there.
    func moveTyping(
        _ update: TypingUpdate?,
        after outcome: IncomingApplyOutcome,
        from envelope: IncomingEnvelope
    ) async {
        guard let typing else { return }
        if let update {
            if update.started {
                await typing.started(conversationID: update.conversationID, aci: update.aci)
            } else {
                await typing.stopped(conversationID: update.conversationID, aci: update.aci)
            }
            return
        }
        switch outcome {
        case let .storedText(_, conversationID), let .storedAttachment(_, conversationID):
            await typing.stopped(conversationID: conversationID, aci: envelope.sourceAci.lowercased())
        default:
            break
        }
    }

    private func typingUpdate(
        groupID: String?,
        started: Bool,
        _ envelope: IncomingEnvelope,
        _ context: StoreContext
    ) throws(EnvelopeFailure) -> TypingUpdate? {
        let conversation: String?
        do {
            conversation = try messages.typingConversation(
                sourceAci: envelope.sourceAci,
                groupID: groupID,
                context: context
            )
        } catch {
            throw .storage
        }
        return conversation.map {
            TypingUpdate(conversationID: $0, aci: envelope.sourceAci.lowercased(), started: started)
        }
    }
}
