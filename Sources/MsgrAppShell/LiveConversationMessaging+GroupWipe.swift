import MsgrAPI
import MsgrProtocol
import MsgrStorage

extension LiveConversationMessaging {
    /// MSGR-33.15-IOS: the group manager whose 404 from any group route (GET, PATCH, invite link) for a held group
    /// wipes it through the ONE wipe (`GroupWiper`), removing its notifications from the notification center.
    static func groupManager(
        groups: GroupStore,
        sender: MessageSender,
        client: MsgrClient,
        messages: MessageStore
    ) -> GroupManager {
        GroupManager(
            groups: groups,
            sender: sender,
            client: client,
            wiper: GroupWiper(
                messages: messages, groups: groups, client: client, notifications: GroupNotificationRemover.live()
            )
        )
    }
}
