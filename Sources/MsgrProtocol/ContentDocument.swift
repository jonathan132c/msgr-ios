import Foundation
import MsgrCore
import MsgrStorage

/// The plaintext both clients encrypt (MSGR-4.6-IOS; `docs/content-schema.md` is the cross-client contract and its
/// JSON vectors are pinned by `ContentDocumentVectorTests`). Version 1 has seven kinds:
///
/// - `{"v":1,"kind":"text","timestamp":<ms>,"body":"…","quote":{"timestamp":<ms>,"authorAci":"…","text":"…"},
///   "expireTimerSeconds":<n>}` (`quote` absent when the text quotes nothing, `expireTimerSeconds` absent when the
///   sender's chat has no disappearing-message timer — MSGR-5.3-IOS);
/// - `{"v":1,"kind":"receipt","type":"delivery"|"read","timestamps":[<ms>, …]}`;
/// - `{"v":1,"kind":"typing","action":"started"|"stopped","timestamp":<ms>}`;
/// - `{"v":1,"kind":"timerUpdate","timestamp":<ms>,"expireTimerSeconds":<n>}` (MSGR-5.3-IOS; 0 turns the timer off);
/// - `{"v":1,"kind":"attachment","timestamp":<ms>,"attachments":[{…}],"body":"…","expireTimerSeconds":<n>}`
///   (MSGR-5.5-IOS; `body` is the optional caption, see `Attachment`; `expireTimerSeconds` as on a text, absent when
///   the sender's chat has no disappearing-message timer);
/// - `{"v":1,"kind":"groupKey","groupId":"…","key":"<base64, 32 bytes>","revision":<n>}` (MSGR-6.3-IOS, always 1:1);
/// - `{"v":1,"kind":"senderKeyDistribution","groupId":"…","distributionMessage":"<base64>"}` (MSGR-6.3-IOS, always
///   1:1: the sender's LibSignalClient `SenderKeyDistributionMessage` for distribution id = the group id).
///
/// Invariants:
/// - Encoding is canonical: UTF-8 JSON, keys sorted (at every level), no whitespace, `/` not escaped — so both clients
///   produce the same bytes for the same document.
/// - Decoding is tolerant: any key order, unknown fields ignored. It never throws: a document that is not valid JSON,
///   has `v != 1`, an unknown `kind`, or a known kind with a missing / mistyped field decodes to `.unsupported`, which
///   the receiver stores as an Unsupported system row instead of dropping it. An attachment document is unsupported
///   unless every file has a UUID `attachmentId`, a 32-byte `key`, a 12-byte `nonce`, a 32-byte `digest`, a
///   non-negative `size`, a `contentType` and `viewOnce`, and there is at least one file.
public enum ContentDocument: Equatable, Sendable {
    /// The one version this build writes and reads.
    public static let version = 1

    /// The quoted message a text refers to.
    public struct Quote: Codable, Equatable, Sendable {
        public let timestamp: Int64
        public let authorAci: String
        public let text: String

        public init(timestamp: Int64, authorAci: String, text: String) {
            self.timestamp = timestamp
            self.authorAci = authorAci
            self.text = text
        }
    }

    /// A text; `expireTimerSeconds` is the sender's disappearing-message timer, nil when it has none.
    case text(timestamp: Int64, body: String, quote: Quote?, expireTimerSeconds: Int? = nil)
    /// Files sent in one message (MSGR-5.5-IOS), with an optional caption; at least one file. `expireTimerSeconds` is
    /// the sender's disappearing-message timer, nil when it has none (as on a text).
    case attachment(timestamp: Int64, body: String?, attachments: [Attachment], expireTimerSeconds: Int? = nil)
    case receipt(ReceiptType, timestamps: [Int64])
    case typing(TypingAction, timestamp: Int64)
    /// The sender changed the chat's disappearing-message timer to `expireTimerSeconds` (0 = Off).
    case timerUpdate(timestamp: Int64, expireTimerSeconds: Int)
    /// The group key of `groupId` at `revision` (MSGR-6.3-IOS): 32 bytes, sent 1:1 to each member device when it is
    /// added and to every remaining one when the key rotates after a removal.
    case groupKey(groupId: String, key: Data, revision: Int)
    /// The sender's sender-key distribution message for `groupId` (MSGR-6.3-IOS), sent 1:1 before its first group
    /// message and again after every rotation.
    case senderKeyDistribution(groupId: String, distributionMessage: Data)
    /// Anything this build cannot read; `timestamp` is the document's own when it carried an integer one.
    case unsupported(timestamp: Int64?)

    /// The canonical bytes (see the type's invariants). `.unsupported` is never sent; it encodes as `{"v":1}`.
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(Wire(self))
        } catch {
            // Strings, integers and arrays of integers always encode.
            preconditionFailure("a content document failed to encode")
        }
    }

    /// The document `data` holds; never throws (see the type's invariants).
    public static func decode(_ data: Data) -> ContentDocument {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .unsupported(timestamp: nil) }
        return wire.document
    }

    /// The JSON shape: every field optional, so decoding never fails on a field another kind carries; nil fields are
    /// omitted when encoding.
    private struct Wire: Codable {
        var v: Int?
        var kind: String?
        var timestamp: Int64?
        var body: String?
        var quote: Quote?
        var type: String?
        var timestamps: [Int64]?
        var action: String?
        var attachments: [AttachmentWire]?
        var expireTimerSeconds: Int?
        var groupId: String?
        var key: Data?
        var revision: Int?
        var distributionMessage: Data?

        init(_ document: ContentDocument) {
            v = ContentDocument.version
            switch document {
            case let .text(timestamp, body, quote, timer):
                kind = "text"
                self.timestamp = timestamp
                self.body = body
                self.quote = quote
                expireTimerSeconds = timer
            case let .attachment(timestamp, body, attachments, timer):
                kind = "attachment"
                self.timestamp = timestamp
                self.body = body
                self.attachments = attachments.map(AttachmentWire.init)
                expireTimerSeconds = timer
            case let .receipt(type, timestamps):
                kind = "receipt"
                self.type = type.rawValue
                self.timestamps = timestamps
            case let .typing(action, timestamp):
                kind = "typing"
                self.action = action.rawValue
                self.timestamp = timestamp
            case let .timerUpdate(timestamp, seconds):
                kind = "timerUpdate"
                self.timestamp = timestamp
                expireTimerSeconds = seconds
            case let .groupKey(groupId, key, revision):
                kind = "groupKey"
                self.groupId = groupId
                self.key = key
                self.revision = revision
            case let .senderKeyDistribution(groupId, message):
                kind = "senderKeyDistribution"
                self.groupId = groupId
                distributionMessage = message
            case .unsupported:
                break
            }
        }

        var document: ContentDocument {
            guard v == ContentDocument.version else { return .unsupported(timestamp: timestamp) }
            switch kind {
            case "text":
                guard let timestamp, let body else { break }
                if let expireTimerSeconds, expireTimerSeconds < 0 {
                    break
                }
                return .text(timestamp: timestamp, body: body, quote: quote, expireTimerSeconds: expireTimerSeconds)
            case "attachment":
                guard let timestamp, let wires = attachments, !wires.isEmpty else { break }
                let parsed = wires.compactMap(\.attachment)
                guard parsed.count == wires.count else { break }
                if let expireTimerSeconds, expireTimerSeconds < 0 {
                    break
                }
                return .attachment(
                    timestamp: timestamp,
                    body: body,
                    attachments: parsed,
                    expireTimerSeconds: expireTimerSeconds
                )
            case "receipt":
                guard let type = type.flatMap(ReceiptType.init(rawValue:)), let timestamps else { break }
                return .receipt(type, timestamps: timestamps)
            case "typing":
                guard let action = action.flatMap(TypingAction.init(rawValue:)), let timestamp else { break }
                return .typing(action, timestamp: timestamp)
            case "timerUpdate":
                guard let timestamp, let expireTimerSeconds, expireTimerSeconds >= 0 else { break }
                return .timerUpdate(timestamp: timestamp, expireTimerSeconds: expireTimerSeconds)
            case "groupKey":
                guard let groupId, !groupId.isEmpty, let key, key.count == 32, let revision,
                      revision >= 0 else { break }
                return .groupKey(groupId: groupId, key: key, revision: revision)
            case "senderKeyDistribution":
                guard let groupId, !groupId.isEmpty, let distributionMessage,
                      !distributionMessage.isEmpty else { break }
                return .senderKeyDistribution(groupId: groupId, distributionMessage: distributionMessage)
            default:
                break
            }
            return .unsupported(timestamp: timestamp)
        }
    }
}
