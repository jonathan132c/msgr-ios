import Foundation
import MsgrCore
import MsgrStorage

/// The one write behind `ConversationMessaging.setNickname` (MSGR-18.5-IOS), shared by the live messaging and the
/// DEBUG UI-test messaging so both store exactly what the contact profile observes: a nil or blank nickname removes it;
/// anything else must be a valid `ContactNickname` (trimmed, 1–32 characters) or nothing is written. The store retitles
/// the conversation and queues the `nicknameSync` publication in the same transaction. Nothing here logs.
enum NicknameWrite {
    /// The nickname the user typed was not a valid one (over 32 characters). Carries no text.
    struct Invalid: Error, Equatable {}

    static func store(
        _ nickname: String?,
        conversationID: String,
        peers: PeerProfileStore,
        now: Date = Date()
    ) throws {
        let raw = ContactNickname.trimmed(nickname ?? "")
        let value: ContactNickname?
        if raw.isEmpty {
            value = nil
        } else {
            guard let valid = ContactNickname(raw) else { throw Invalid() }
            value = valid
        }
        try peers.setNickname(
            conversationID: conversationID,
            nickname: value,
            now: Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        )
    }
}
