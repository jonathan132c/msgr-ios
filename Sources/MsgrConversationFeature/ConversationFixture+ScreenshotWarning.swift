#if DEBUG
    import Foundation
    import MsgrCore
    import MsgrStorage

    /// DEBUG builds only (MSGR-33.7-IOS): a peer whose primary device allows screenshots, for the
    /// `-msgr-ui-test-screenshot-warning` launch. Written through `PeerProfileStore` exactly as a real fetch records it
    /// (the peer's key learned, then one successful fetch whose sealed flag opened to `true`), so the chat list, the
    /// header, the contact profile and Group info's roster read it through the production snapshot queries. The plain
    /// launches never call this: there nobody allows screenshots and no dot is drawn.
    public extension ConversationFixture {
        /// The (made-up) profile key the fixture records the flag under.
        static let screenshotFlagProfileKey = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)

        /// Records `aci` as a peer called `name` whose stored screenshot flag is true in `database`. Run after `seed`.
        static func seedPeerScreenshotFlag(
            aci: String,
            name: String,
            database: MsgrDatabase,
            now: Int64 = 0
        ) throws(MsgrStorageError) {
            let peers = PeerProfileStore(database: database)
            try peers.learnProfileKey(aci: aci, key: screenshotFlagProfileKey)
            try peers.recordFetch(
                aci: aci,
                key: screenshotFlagProfileKey,
                profile: FetchedProfile(name: ProfileName(name), about: nil, avatar: nil, screenshotsAllowed: true),
                now: now
            )
        }
    }
#endif
