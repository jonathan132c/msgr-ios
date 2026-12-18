#if DEBUG
    import Foundation
    import MsgrCore
    import MsgrStorage

    /// DEBUG builds only (MSGR-33.7-IOS): the data behind `-msgr-ui-test-chats screenshot-dot`.
    public extension ConversationFixture {
        /// The (made-up) profile key and version token Mara's flagged fetch is recorded under.
        static let flaggedProfileKey = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)
        static let flaggedVersion = "ui-test-flag-v1"

        /// Records Mara's fetched profile with `screenshotsAllowed: true`, written exactly as a real fetch writes it.
        /// Run after `seed`.
        static func seedFlaggedPeer(database: MsgrDatabase, now: Int64 = 0) throws(MsgrStorageError) {
            let peers = PeerProfileStore(database: database)
            try peers.learnProfileKey(aci: peerAci, key: flaggedProfileKey)
            try peers.recordFetch(
                aci: peerAci,
                key: flaggedProfileKey,
                profile: FetchedProfile(
                    name: ProfileName(title),
                    about: nil,
                    avatar: nil,
                    version: flaggedVersion,
                    screenshotsAllowed: true
                ),
                now: now
            )
        }
    }

    public extension GroupInfoFixture {
        /// Group info's roster for the screenshot-dot launch: Ines (flagged) and a second member (not flagged).
        static let flaggedMemberID = inesMemberID
        static let unflaggedMemberID = "priya-raman"

        static var screenshotDotInfo: GroupInfo {
            var info = GroupInfoFixture.info
            info.members = info.members.map { member in
                GroupInfoMember(
                    id: member.id,
                    name: member.name,
                    label: member.label,
                    isAdmin: member.isAdmin,
                    isSelf: member.isSelf,
                    screenshotsAllowed: member.id == inesMemberID
                )
            } + [
                GroupInfoMember(
                    id: unflaggedMemberID,
                    name: "Priya Raman",
                    label: nil,
                    isAdmin: false,
                    isSelf: false,
                    screenshotsAllowed: false
                ),
            ]
            return info
        }
    }
#endif
