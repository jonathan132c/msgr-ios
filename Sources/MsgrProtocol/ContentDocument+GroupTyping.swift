import Foundation
import MsgrCore

/// The GROUP `typing` document (MSGR-22.2-IOS, docs/content-schema.md "Typing in a group"):
///
/// `{"v":1,"kind":"typing","action":"started"|"stopped","timestamp":<ms>,"groupId":"<lowercase uuid>"}`
///
/// Invariants:
/// - Encoding writes the keys in EXACTLY that order — the producer's (msgr-android, MSGR-22.1-ANDROID) and the doc's
///   `typing-started-group` / `typing-stopped-group` vectors', pinned byte for byte by TypingGroupVectorTests — not
///   the sorted order every other kind uses, because the doc requires the group sender to reproduce those bytes.
///   `groupId` is written lowercased, as the decoder reads it.
/// - A typing WITHOUT `groupId` (a 1:1 signal) never comes here: it keeps its sorted, pre-22.4 bytes.
/// - Decoding is unchanged (any key order; a `groupId` that is not a UUID is Unsupported). Nothing here logs.
extension ContentDocument {
    /// The canonical bytes of a group `typing` document, keys in the vectors' order.
    static func groupTypingBytes(_ action: TypingAction, timestamp: Int64, groupId: String) -> Data {
        let json = "{\"v\":\(version),\"kind\":\"typing\",\"action\":\(jsonString(action.rawValue)),"
            + "\"timestamp\":\(timestamp),\"groupId\":\(jsonString(groupId.lowercased()))}"
        return Data(json.utf8)
    }
}
