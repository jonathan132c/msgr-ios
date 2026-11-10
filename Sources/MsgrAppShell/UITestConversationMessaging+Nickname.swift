#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrStorage

    /// MSGR-18.5-IOS: the contact-profile launch's nickname sheet writes the store the screen observes, through the
    /// same `NicknameWrite` the live messaging uses (a UI-test launch builds no delivery, so nothing is published).
    extension UITestConversationMessaging {
        func setNickname(conversationID: String, nickname: String?) async throws {
            try NicknameWrite.store(
                nickname,
                conversationID: conversationID,
                peers: PeerProfileStore(database: database.database())
            )
        }
    }
#endif
