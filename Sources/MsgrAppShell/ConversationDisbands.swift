import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
import MsgrProtocol
import MsgrStorage

/// Applies relay-authorized deletion events before the app pulls its mailbox.
struct ConversationDisbands: Sendable {
    let client: MsgrClient
    let messages: MessageStore
    let wiper: GroupWiper
    let notifications: any GroupNotificationCancelling

    func sync() async {
        do {
            while !Task.isCancelled {
                let events = try await client.fetchConversationDisbands()
                for event in events {
                    try await apply(event)
                    try await client.acknowledgeConversationDisband(event.id)
                }
                if events.count < 100 {
                    return
                }
            }
        } catch {
            // The relay retains every event whose wipe or acknowledgement failed.
        }
    }

    func disbandDirect(conversationID: String) async throws {
        let peer = try messages.recipientAci(conversationID: conversationID)
        let event = try await client.disbandDirect(peer: peer)
        guard event.kind == .direct, event.target.uuidString.lowercased() == peer else {
            throw MsgrStorageError.writeFailed
        }
        try await apply(event)
        try? await client.acknowledgeConversationDisband(event.id)
    }

    func disbandGroup(_ groupID: String) async throws {
        // Older relays accept group deletion without queuing the members' wipes.
        // Require the durable event API before using this action.
        _ = try await client.fetchConversationDisbands()
        try await client.deleteGroup(id: groupID)
        try await wiper.wipe(groupID: groupID)
    }

    private func apply(_ event: ConversationDisbandEvent) async throws {
        let target = event.target.uuidString.lowercased()
        switch event.kind {
        case .group:
            try await wiper.wipe(groupID: target)
        case .direct:
            let removed = try messages.applyDirectDisband(peer: target, cutoff: event.cutoff)
            await notifications.cancelNotifications(messageIDs: removed)
        }
    }
}

extension AppEnvironment {
    static func makeDisbandSync(
        client: MsgrClient, messages: MessageStore, database: MsgrDatabase
    ) -> (GroupWiper, @Sendable () async -> Void) {
        let notifications = GroupNotificationRemover.live()
        let wiper = GroupWiper(
            messages: messages, groups: GroupStore(database: database), client: client, notifications: notifications
        )
        let service = ConversationDisbands(
            client: client, messages: messages, wiper: wiper, notifications: notifications
        )
        return (wiper, { await service.sync() })
    }
}

@MainActor
extension AppEnvironment {
    func makeChatRemoval(credential: DeviceCredential) -> ChatRemoval {
        let database = database
        let files = attachmentFiles
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        return ChatRemoval(
            canDisbandGroup: { id in
                guard let db = try? database.database(),
                      let group = try? GroupStore(database: db).group(conversationID: id)
                else { return false }
                return group.role(of: credential.aci) == .admin
            },
            perform: { id, disband, group in
                try await Task.detached {
                    let db = try database.database()
                    let messages = MessageStore(database: db, attachmentFiles: files)
                    let notifications = GroupNotificationRemover.live()
                    guard disband else {
                        let removed = try messages.deleteConversationForMe(id)
                        await notifications.cancelNotifications(messageIDs: removed)
                        return
                    }
                    let groups = GroupStore(database: db)
                    let wiper = GroupWiper(
                        messages: messages, groups: groups, client: client, notifications: notifications
                    )
                    let service = ConversationDisbands(
                        client: client, messages: messages, wiper: wiper, notifications: notifications
                    )
                    if group {
                        guard let record = try groups.group(conversationID: id),
                              record.role(of: credential.aci) == .admin
                        else { throw MsgrStorageError.writeFailed }
                        try await service.disbandGroup(record.id)
                    } else {
                        try await service.disbandDirect(conversationID: id)
                    }
                }.value
            }
        )
    }
}
