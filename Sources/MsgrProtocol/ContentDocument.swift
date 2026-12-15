import Foundation
import MsgrCore
import MsgrStorage

/// The plaintext both clients encrypt (MSGR-4.6-IOS; `docs/content-schema.md` is the cross-client contract and its
/// JSON vectors are pinned by `ContentDocumentVectorTests`). Version 1 has eleven kinds:
///
/// - `{"v":1,"kind":"text","timestamp":<ms>,"body":"…","quote":{"timestamp":<ms>,"authorAci":"…","text":"…"},
///   "profileKey":"<base64>","expireTimerSeconds":<n>}` (`quote` absent when the text quotes nothing; `profileKey`,
///   MSGR-2.9-IOS, absent when the sender shares none — an optional FIELD, not a new kind, so a client that predates
///   it still reads the text; `expireTimerSeconds` absent when the sender's chat has no disappearing-message timer —
///   MSGR-5.3-IOS; `linkPreview` absent without a preview card — MSGR-5.13-IOS, `ContentDocument.LinkPreview`;
///   `storyContext` absent unless the text replies to a story — MSGR-23.6-IOS, `ContentDocument.StoryContext`);
/// - `{"v":1,"kind":"receipt","type":"delivery"|"read","timestamps":[<ms>, …]}`;
/// - `{"v":1,"kind":"typing","action":"started"|"stopped","timestamp":<ms>,"groupId":"…"}` (`groupId` MSGR-22.4-IOS:
///   absent on a 1:1 signal, else the sender's group; not a UUID string = Unsupported, never a 1:1 signal);
/// - `{"v":1,"kind":"timerUpdate","timestamp":<ms>,"expireTimerSeconds":<n>}` (MSGR-5.3-IOS; 0 turns the timer off);
/// - `{"v":1,"kind":"attachment","timestamp":<ms>,"attachments":[{…}],"body":"…","expireTimerSeconds":<n>,
///   "groupId":"…"}` (MSGR-5.5-IOS; `body` is the optional caption, see `Attachment`; `expireTimerSeconds` as on a
///   text, absent when the sender's chat has no disappearing-message timer; `groupId` MSGR-6.12-IOS: absent on a 1:1
///   attachment, else the group of the fan-out; not a UUID string = Unsupported);
/// - `{"v":1,"kind":"reaction","timestamp":<ms>,"targetTimestamp":<ms>,"targetAuthorAci":"…","emoji":"…",
///   "remove":<bool>}` (MSGR-5.7-IOS: one reaction per sender per message, replaced on change, `remove` clears it;
///   MSGR-23.6-IOS: `"story":true`, written only when true, makes the target a story);
/// - `{"v":1,"kind":"edit","timestamp":<ms>,"targetTimestamp":<ms>,"body":"…"}` (MSGR-5.7-IOS: only the original
///   sender's, within 24 h of the original);
/// - `{"v":1,"kind":"pin","timestamp":<ms>,"targetTimestamp":<ms>,"targetAuthorAci":"…","unpin":<bool>}`
///   (MSGR-5.7-IOS: at most 3 pinned per 1:1 chat);
/// - `{"v":1,"kind":"groupKey","groupId":"…","key":"<base64, 32 bytes>","revision":<n>}` (MSGR-6.3-IOS, always 1:1);
/// - `{"v":1,"kind":"senderKeyDistribution","groupId":"…","distributionMessage":"<base64>"}` (MSGR-6.3-IOS, always
///   1:1: the sender's LibSignalClient `SenderKeyDistributionMessage` for distribution id = the group id);
/// - `{"v":1,"kind":"sentSync","destinationAci":"…","timestamp":<ms>,"content":<the original document>}`
///   (MSGR-7.3-IOS): this account's own copy of what it sent to `destinationAci`, for its other devices. The nested
///   document is any other kind except `sentSync` itself; one that is unreadable makes the whole document Unsupported.
/// - `{"v":1,"kind":"call",…}` (MSGR-8.3-IOS, see `CallContent`): call signaling, never stored as a message row.
/// - `{"v":1,"kind":"snapshotRequest","timestamp":<ms>}` and `{"v":1,"kind":"snapshotChunk",…}` (MSGR-7.4-IOS, see
///   ContentDocument+LinkedState.swift and docs/linked-initial-state.md): the linked-device initial state, only ever
///   honoured inside an own-account `sync` envelope.
/// - `readSync`, `deleteSync`, `blockSync`, `folderSync`, `privacySync` and (MSGR-18.5-IOS) `nicknameSync` (see
///   ContentDocument+AccountState.swift and docs/linked-account-state.md): the linked-device account-state changes,
///   also only ever honoured inside an own-account `sync` envelope. `sentSync` itself is unchanged; MSGR-7.5-IOS only
///   APPLIES more of its nested kinds (reaction, edit, pin, timerUpdate).
/// - `groupDisband` (MSGR-33.15-IOS, ContentDocument+GroupDisband.swift): always 1:1, confirmed before any wipe.
///
/// Invariants:
/// - Encoding is canonical: UTF-8 JSON, keys sorted (at every level), no whitespace, `/` not escaped — so both clients
///   produce the same bytes for the same document. Two exceptions: `nicknameSync` (MSGR-18.5-IOS) is written in its
///   contract's own key order `v, kind, timestamp, peerAci, nickname` (ContentDocument+Nickname.swift), and a GROUP
///   `typing` (MSGR-22.2-IOS) in its vectors' order `v, kind, action, timestamp, groupId`
///   (ContentDocument+GroupTyping.swift); a 1:1 `typing` stays sorted.
///   Stories also preserve Android's committed field order (ContentDocument+Story.swift).
/// - Decoding is tolerant: any key order, unknown fields ignored. It never throws: a document that is not valid JSON,
///   has `v != 1`, an unknown `kind`, or a known kind with a missing / mistyped field decodes to `.unsupported`, which
///   the receiver stores as an Unsupported system row instead of dropping it.
/// - A text's `profileKey` is standard base64 of exactly 32 bytes; anything else (not a string, not base64, another
///   length) is ignored and the text still decodes with `profileKey` nil — a malformed key never costs the message.
///   Only texts carry it: receipts and typing indicators reach message-request strangers automatically, so sharing the
///   key there would hand the profile to anyone who messages this account.
/// - An attachment document is unsupported unless every file has a UUID `attachmentId`, a 32-byte `key`, a
///   12-byte `nonce`, a 32-byte `digest`, a
///   non-negative `size`, a `contentType` and `viewOnce`, and there is at least one file.
public enum ContentDocument: Equatable, Sendable {
    /// The one version this build writes and reads.
    public static let version = 1

    /// A profile key's only valid length in bytes.
    public static let profileKeyLength = 32

    /// A text; `profileKey` is the sender's shared profile key (nil when it shares none), `expireTimerSeconds` the
    /// sender's disappearing-message timer, nil when it has none; `linkPreview` its optional card (MSGR-5.13-IOS);
    /// `storyContext` the story it privately replies to (MSGR-23.6-IOS, ContentDocument+StoryReply.swift).
    case text(
        timestamp: Int64,
        body: String,
        quote: Quote?,
        profileKey: Data? = nil,
        expireTimerSeconds: Int? = nil,
        linkPreview: LinkPreview? = nil,
        storyContext: StoryContext? = nil,
        blockScreenshotters: Bool = false
    )
    /// Files sent in one message (MSGR-5.5-IOS), with an optional caption; at least one file. `expireTimerSeconds` is
    /// the sender's disappearing-message timer, nil when it has none (as on a text). `groupId` (MSGR-6.12-IOS,
    /// lowercased) names the group of a group fan-out, nil for 1:1.
    case attachment(
        timestamp: Int64, body: String?, attachments: [Attachment], expireTimerSeconds: Int? = nil,
        groupId: String? = nil
    )
    case receipt(ReceiptType, timestamps: [Int64])
    /// The sender started or stopped typing; `groupId` (MSGR-22.4-IOS, lowercased) names its group, nil for 1:1.
    case typing(TypingAction, timestamp: Int64, groupId: String? = nil)
    /// The sender changed the chat's disappearing-message timer to `expireTimerSeconds` (0 = Off).
    case timerUpdate(timestamp: Int64, expireTimerSeconds: Int)
    /// `sender` reacted with `emoji` to the message (`targetTimestamp`, `targetAuthorAci`), or took that reaction back
    /// (`remove`). `timestamp` is the reaction's own send time. `story` (MSGR-23.6-IOS) makes `target` a story.
    case reaction(timestamp: Int64, target: Target, emoji: String, remove: Bool, story: Bool = false)
    /// The sender replaced the body of its own message at `targetTimestamp` with `body`; `timestamp` is the edit's own
    /// send time (the 24 h window is measured from the original to it).
    case edit(timestamp: Int64, targetTimestamp: Int64, body: String)
    /// The sender pinned (or, with `unpin`, unpinned) the message `target`; `timestamp` is the pin's own send time.
    case pin(timestamp: Int64, target: Target, unpin: Bool)
    /// The group key of `groupId` at `revision` (MSGR-6.3-IOS): 32 bytes, sent 1:1 to each member device when it is
    /// added and to every remaining one when the key rotates after a removal.
    case groupKey(groupId: String, key: Data, revision: Int)
    /// The sender's sender-key distribution message for `groupId` (MSGR-6.3-IOS), sent 1:1 before its first group
    /// message and again after every rotation.
    case senderKeyDistribution(groupId: String, distributionMessage: Data)
    /// This account's own copy of `content`, which it sent to `destinationAci` at `timestamp` (MSGR-7.3-IOS own-device
    /// fan-out). Only ever accepted from the account's own aci.
    indirect case sentSync(destinationAci: String, timestamp: Int64, content: ContentDocument)
    /// MSGR-6.19-IOS: the own copy of group message `content` sent to `groupId` (lowercased) at `timestamp`: wire kind
    /// `sentSync`, `groupId` instead of `destinationAci` (ContentDocument+Nested.swift). Only from the own aci.
    indirect case groupSentSync(groupId: String, timestamp: Int64, content: ContentDocument)
    /// One call-signaling step (MSGR-8.3-IOS): handed to the call coordinator, never stored as a message.
    case call(CallContent)
    /// A receive-only story, never applied as a conversation message.
    case story(Story)
    /// A linked device asks the primary for the initial linked-device state (MSGR-7.4-IOS).
    case snapshotRequest(timestamp: Int64)
    /// One consecutive byte range of the initial linked-device state (MSGR-7.4-IOS), see `SnapshotChunk`.
    case snapshotChunk(SnapshotChunk)
    /// One linked-device account-state change (MSGR-7.5-IOS), see `AccountState`.
    case accountState(AccountState)
    /// An admin disbanded `groupId` (lowercased) at `timestamp`: only a hint, confirmed by `GET /groups/{id}`.
    case groupDisband(groupId: String, timestamp: Int64)
    /// The sender requires (or, false, no longer requires) that the other person's devices block screenshots in this
    /// 1:1 chat (MSGR-33.10-IOS, ContentDocument+ScreenshotPolicy.swift). `blockScreenshotters` on a `.text` is the
    /// same requirement carried by a text, so a peer that lost its state relearns it.
    case screenshotPolicy(blockScreenshotters: Bool, timestamp: Int64)
    /// Whether the sender cannot read this 1:1 chat now (MSGR-33.16-IOS, ContentDocument+ScreenshotLock.swift).
    case screenshotLock(locked: Bool, timestamp: Int64)
    /// Anything this build cannot read; `timestamp` is the document's own when it carried an integer one.
    case unsupported(timestamp: Int64?)

    /// The canonical bytes (see the type's invariants). `.unsupported` is never sent; it encodes as `{"v":1}`.
    public func encoded() -> Data {
        if case let .story(story) = self {
            return story.encoded()
        }
        // MSGR-18.5-IOS: the one kind whose contract fixes its key order (ContentDocument+Nickname.swift).
        if case let .accountState(.nicknameSync(timestamp, peerAci, nickname)) = self {
            return Self.nicknameSyncBytes(timestamp: timestamp, peerAci: peerAci, nickname: nickname)
        }
        // MSGR-22.2-IOS: a GROUP typing keeps its vectors' key order (ContentDocument+GroupTyping.swift); a 1:1 typing
        // stays on the sorted path below, byte for byte the document it always was.
        if case let .typing(action, timestamp, groupId?) = self {
            return Self.groupTypingBytes(action, timestamp: timestamp, groupId: groupId)
        }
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
    /// Every other kind is parsed once: the story decoder runs only for `kind == "story"`.
    public static func decode(_ data: Data) -> ContentDocument {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else {
            // A story the Wire shape cannot hold still keeps its own timestamp in the unsupported row.
            guard let header = try? JSONDecoder().decode(StoryHeader.self, from: data), header.kind == "story" else {
                return .unsupported(timestamp: nil)
            }
            return decodeStory(data, timestamp: header.timestamp)
        }
        return wire.kind == "story" ? decodeStory(data, timestamp: wire.timestamp) : wire.document
    }
}

/// The wire shape, kept out of the enum body for its length limit (MSGR-7.5-IOS moved it, unchanged but for the
/// account-state fields).
extension ContentDocument {
    /// The JSON shape: every field optional, so decoding never fails on a field another kind carries; nil fields are
    /// omitted when encoding. Module-internal (not private) so the per-kind helpers can live beside their kinds
    /// (CallContent.swift, ContentDocument+LinkedState.swift) and this file stays within its length limit.
    struct Wire: Codable {
        var v: Int?
        var kind: String?
        var timestamp: Int64?
        var body: String?
        var quote: Quote?
        var type: String?
        var timestamps: [Int64]?
        var action: String?
        var targetTimestamp: Int64?
        var targetAuthorAci: String?
        var emoji: String?
        var remove: Bool?
        var unpin: Bool?
        var profileKey: LenientString?
        var attachments: [AttachmentWire]?
        var expireTimerSeconds: Int?
        var groupId: String?
        var key: Data?
        var revision: Int?
        var distributionMessage: Data?
        var destinationAci: String?
        var content: Nested?
        var callId: String?
        var sdp: String?
        var candidates: [CallContent.Candidate]?
        var video: Bool?
        var reason: String?
        var linkPreview: LenientLinkPreview?
        var snapshotId: String?
        var index: Int?
        var total: Int?
        var data: LenientString?
        var peerAci: String?
        var blocked: Bool?
        var folders: [SyncedFolder]?
        var readReceipts: Bool?
        var typingIndicators: Bool?
        var linkPreviews: Bool?
        var defaultTimerSeconds: Int?
        var nickname: String?
        var storyContext: StoryContext?
        var story: Bool?
        var blockScreenshotters: LenientBool?
        var locked: LenientBool?

        init(_ document: ContentDocument) {
            v = ContentDocument.version
            switch document {
            case let .text(timestamp, body, quote, profileKey, timer, preview, storyContext, blocks):
                self.storyContext = storyContext
                blockScreenshotters = blocks ? LenientBool(true) : nil // MSGR-33.10-IOS: only when true.
                kind = "text"
                self.timestamp = timestamp
                self.body = body
                self.quote = quote
                self.profileKey = Self.wireProfileKey(profileKey)
                expireTimerSeconds = timer
                linkPreview = preview.map(LenientLinkPreview.init)
            case let .attachment(timestamp, body, attachments, timer, groupId):
                kind = "attachment"
                self.timestamp = timestamp
                self.body = body
                self.attachments = attachments.map(AttachmentWire.init)
                expireTimerSeconds = timer
                self.groupId = groupId
            case let .receipt(type, timestamps):
                kind = "receipt"
                self.type = type.rawValue
                self.timestamps = timestamps
            case let .typing(action, timestamp, groupId):
                kind = "typing"
                self.action = action.rawValue
                self.timestamp = timestamp
                self.groupId = groupId
            case let .timerUpdate(timestamp, seconds):
                kind = "timerUpdate"
                self.timestamp = timestamp
                expireTimerSeconds = seconds
            case .reaction, .edit, .pin, .sentSync, .groupSentSync, .snapshotRequest, .snapshotChunk, .accountState,
                 .story, .groupDisband, .screenshotPolicy, .screenshotLock:
                setInteraction(document)
            case let .groupKey(groupId, key, revision):
                kind = "groupKey"
                self.groupId = groupId
                self.key = key
                self.revision = revision
            case let .senderKeyDistribution(groupId, message):
                kind = "senderKeyDistribution"
                self.groupId = groupId
                distributionMessage = message
            case let .call(call):
                ContentDocument.setCall(call, on: &self)
            case .unsupported:
                break
            }
        }

        /// The reaction / edit / pin fields (MSGR-5.7-IOS), the own-device `sentSync` copy (MSGR-7.3-IOS) and the
        /// linked-state documents (MSGR-7.4-IOS); kept out of `init` for its complexity limit.
        private mutating func setInteraction(_ document: ContentDocument) {
            switch document {
            case let .sentSync(destinationAci, timestamp, content):
                kind = "sentSync"
                self.destinationAci = destinationAci
                self.timestamp = timestamp
                self.content = Nested(Wire(content))
            case let .groupSentSync(groupId, timestamp, content):
                setGroupSentSync(groupId: groupId, timestamp: timestamp, content: content)
            case let .reaction(timestamp, target, emoji, remove, story):
                kind = "reaction"
                self.timestamp = timestamp
                targetTimestamp = target.timestamp
                targetAuthorAci = target.authorAci
                self.emoji = emoji
                self.remove = remove
                self.story = story ? true : nil // MSGR-23.6-IOS: only when true; message reactions keep their bytes.
            case let .edit(timestamp, targetTimestamp, body):
                kind = "edit"
                self.timestamp = timestamp
                self.targetTimestamp = targetTimestamp
                self.body = body
            case let .pin(timestamp, target, unpin):
                kind = "pin"
                self.timestamp = timestamp
                targetTimestamp = target.timestamp
                targetAuthorAci = target.authorAci
                self.unpin = unpin
            case .snapshotRequest, .snapshotChunk:
                ContentDocument.setLinkedState(document, on: &self)
            case let .accountState(state):
                ContentDocument.setAccountState(state, on: &self)
            case .story:
                // Stories have their own strict decoder and ordered writer; they cannot be nested in sentSync.
                kind = "story"
            default:
                setGroupDisband(document) // MSGR-33.15-IOS (ContentDocument+GroupDisband.swift); else nothing.
                setScreenshotPolicy(document) // MSGR-33.10-IOS (ContentDocument+ScreenshotPolicy.swift); else nothing.
                setScreenshotLock(document) // MSGR-33.16-IOS (ContentDocument+ScreenshotLock.swift); else nothing.
            }
        }

        /// The target of a reaction or pin: both fields present, the aci non-blank.
        private var target: Target? {
            guard let targetTimestamp, let targetAuthorAci, !targetAuthorAci.isEmpty else { return nil }
            return Target(timestamp: targetTimestamp, authorAci: targetAuthorAci)
        }

        var document: ContentDocument {
            guard v == ContentDocument.version else { return .unsupported(timestamp: timestamp) }
            if kind == "groupDisband" {
                return groupDisband ?? .unsupported(timestamp: timestamp)
            }
            switch kind {
            case "text":
                if let text = textDocument {
                    return text
                }
            case "screenshotPolicy", "screenshotLock":
                if let screenshot = screenshotDocument {
                    return screenshot
                }
            case "attachment":
                if let attachment = attachmentDocument {
                    return attachment
                }
            case "receipt":
                guard let type = type.flatMap(ReceiptType.init(rawValue:)), let timestamps else { break }
                return .receipt(type, timestamps: timestamps)
            case "typing":
                guard let action = action.flatMap(TypingAction.init(rawValue:)), let timestamp else { break }
                // MSGR-22.4-IOS: a present groupId must be one safe id; anything else is never re-read as 1:1.
                guard let groupId else { return .typing(action, timestamp: timestamp) }
                guard let group = UUID(uuidString: groupId) else { break }
                return .typing(action, timestamp: timestamp, groupId: group.uuidString.lowercased())
            case "timerUpdate":
                guard let timestamp, let expireTimerSeconds, expireTimerSeconds >= 0 else { break }
                return .timerUpdate(timestamp: timestamp, expireTimerSeconds: expireTimerSeconds)
            case "reaction":
                guard let timestamp, let target, let emoji, ReactionEmoji.isValid(emoji) else { break }
                return .reaction(
                    timestamp: timestamp, target: target, emoji: emoji, remove: remove ?? false, story: story ?? false
                )
            case "edit":
                guard let timestamp, let targetTimestamp, let body else { break }
                return .edit(timestamp: timestamp, targetTimestamp: targetTimestamp, body: body)
            case "pin":
                guard let timestamp, let target else { break }
                return .pin(timestamp: timestamp, target: target, unpin: unpin ?? false)
            case "groupKey":
                guard let groupId, !groupId.isEmpty, let key, key.count == 32, let revision,
                      revision >= 0 else { break }
                return .groupKey(groupId: groupId, key: key, revision: revision)
            case "senderKeyDistribution":
                guard let groupId, !groupId.isEmpty, let distributionMessage,
                      !distributionMessage.isEmpty else { break }
                return .senderKeyDistribution(groupId: groupId, distributionMessage: distributionMessage)
            case "sentSync":
                if let sentSync {
                    return sentSync
                }
            case "call":
                if let call = ContentDocument.call(in: self) {
                    return .call(call)
                }
            case "snapshotRequest", "snapshotChunk":
                if let linked = ContentDocument.linkedState(in: self) {
                    return linked
                }
            case "readSync", "deleteSync", "blockSync", "folderSync", "privacySync", "nicknameSync":
                if let state = ContentDocument.accountState(in: self) {
                    return .accountState(state)
                }
            default:
                break
            }
            return .unsupported(timestamp: timestamp)
        }
    }
}
