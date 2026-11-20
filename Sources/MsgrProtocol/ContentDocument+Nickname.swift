import Foundation
import MsgrCore

/// The `nicknameSync` account-state document (MSGR-18.5-IOS, `msgr-nickname-sync-v1`, docs/linked-account-state.md):
///
/// `{"v":1,"kind":"nicknameSync","timestamp":<ms>,"peerAci":"<aci>","nickname":"<string>"}`
///
/// Invariants:
/// - Encoding writes the keys in EXACTLY that order (the contract's, pinned byte for byte by the vectors in
///   Tests/Fixtures/linked-account-state-vectors.json), no whitespace, `/` unescaped — the only document that does not
///   use the sorted-keys encoder, because the contract fixes its order and sorted keys would emit
///   `kind, nickname, peerAci, timestamp, v`. String values are escaped by the same `JSONEncoder` the other kinds use.
/// - Decoding accepts any key order (like every kind), and requires every field: `v` 1, `timestamp` an integer,
///   `peerAci` a lowercase UUID, `nickname` a string that is "" (removed) or 1–32 user-perceived characters after
///   trimming (`ContactNickname`). Anything missing, mistyped, null or invalid decodes to `.unsupported`.
/// - It is honoured ONLY inside an own-account `sync` envelope (`EnvelopeProcessor`); it is never sent to the peer or
///   to the relay in plaintext. Nothing here logs.
extension ContentDocument {
    /// The canonical bytes of a `nicknameSync` document, keys in the contract's order.
    static func nicknameSyncBytes(timestamp: Int64, peerAci: String, nickname: String) -> Data {
        let json = "{\"v\":\(version),\"kind\":\"nicknameSync\",\"timestamp\":\(timestamp),"
            + "\"peerAci\":\(jsonString(peerAci)),\"nickname\":\(jsonString(nickname))}"
        return Data(json.utf8)
    }

    /// `value` as a JSON string literal, escaped exactly as the canonical encoder escapes (no `/` escaping). Shared by
    /// the other hand-ordered document, the group `typing` (ContentDocument+GroupTyping.swift).
    static func jsonString(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let literal = String(bytes: data, encoding: .utf8) else {
            // A Swift String always encodes as a JSON string.
            preconditionFailure("a string failed to encode")
        }
        return literal
    }

    /// `wire`'s `nicknameSync` when every field is present and valid; nil (so Unsupported) otherwise.
    static func nicknameSync(in wire: Wire, at timestamp: Int64) -> AccountState? {
        guard let peer = wire.peerAci, isAci(peer), let nickname = wire.nickname,
              nickname.isEmpty || ContactNickname(nickname) != nil
        else { return nil }
        return .nicknameSync(timestamp: timestamp, peerAci: peer, nickname: nickname)
    }
}
