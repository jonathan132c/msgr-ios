#if DEBUG
    import Foundation
    import MsgrCore
    import MsgrStorage

    /// DEBUG builds only (MSGR-2.15-IOS): Mara's profile picture for the `-msgr-ui-test-chats conversation-avatar`
    /// launch, written through `PeerProfileStore` exactly as a real fetch records it (her key learned, then one
    /// successful fetch carrying the JPEG and a version token), so the chat list and the header read it through the
    /// production snapshot queries. The plain `conversation` launch never calls this: there Mara has no picture and
    /// both surfaces show the initials placeholder.
    public extension ConversationFixture {
        /// The (made-up) profile key and version token the fixture records the picture under.
        static let avatarProfileKey = Data(repeating: 0x5C, count: PeerProfileStore.keyLength)
        static let avatarVersion = "ui-test-avatar-v1"

        /// Records `jpeg` as Mara's fetched profile picture in `database` (her name unchanged). Run after `seed`.
        static func seedPeerAvatar(_ jpeg: Data, database: MsgrDatabase, now: Int64 = 0) throws(MsgrStorageError) {
            let peers = PeerProfileStore(database: database)
            try peers.learnProfileKey(aci: peerAci, key: avatarProfileKey)
            try peers.recordFetch(
                aci: peerAci,
                key: avatarProfileKey,
                profile: FetchedProfile(name: ProfileName(title), about: nil, avatar: jpeg, version: avatarVersion),
                now: now
            )
        }
    }
#endif
