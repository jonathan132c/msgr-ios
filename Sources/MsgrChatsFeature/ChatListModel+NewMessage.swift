import MsgrStorage

public extension ChatListModel {
    /// The iPad New message sheet's contacts (MSGR-32.6-IOS): every accepted, unblocked direct conversation by name,
    /// independent of the selected folder and the search text. One narrow store read (`newMessageContacts()`), run
    /// off the main actor on the store `start()` opened, else on a fresh one from the same factory. A failed read
    /// answers none and sets `newMessageContactsFailed`. Local only: this module never reaches the network.
    func newMessageContacts() async -> [NewMessageContact] {
        let open = store
        let makeStore = makeStore
        let records: [NewMessageContactRecord]? = await Task.detached(priority: .userInitiated) {
            do throws(MsgrStorageError) {
                if let open {
                    return try open.newMessageContacts()
                }
                return try makeStore().newMessageContacts()
            } catch {
                return nil
            }
        }.value
        newMessageContactsFailed = records == nil
        return (records ?? []).map { NewMessageContact(record: $0) }
    }
}
