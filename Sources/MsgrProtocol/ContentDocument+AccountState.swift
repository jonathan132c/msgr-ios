import Foundation
import MsgrStorage

/// The linked-device account-state documents (MSGR-7.5-IOS, `msgr-linked-account-state-v1`,
/// docs/linked-account-state.md). Together with the existing `sentSync` — whose nested `content` may now also be a
/// `reaction`, `edit`, `pin` or `timerUpdate` this account sent — they are the CLOSED event inventory:
///
/// - `{"v":1,"kind":"readSync","timestamp":<ms>,"type":"delivery"|"read","targetAuthorAci":"<aci>",
///   "timestamps":[<ms>, …]}` — this account acknowledged the author's messages with those content timestamps;
/// - `{"v":1,"kind":"deleteSync","timestamp":<ms>,"targetAuthorAci":"<aci>","targetTimestamp":<ms>}` — this account
///   deleted that message on every one of its devices (an author equal to the account's own aci: its own message);
/// - `{"v":1,"kind":"blockSync","timestamp":<ms>,"peerAci":"<aci>","blocked":<bool>}` — sent after the server's 2xx;
/// - `{"v":1,"kind":"folderSync","timestamp":<ms>,"folders":[{"id":"<uuid>","name":"…","memberAcis":["<aci>", …],
///   "memberGroupIds":["…", …]}, …]}` — the whole folder list, order = array order;
/// - `{"v":1,"kind":"privacySync","timestamp":<ms>,"readReceipts":<bool>,"typingIndicators":<bool>,
///   "linkPreviews":<bool>,"defaultTimerSeconds":<n>}`;
/// - `{"v":1,"kind":"nicknameSync","timestamp":<ms>,"peerAci":"<aci>","nickname":"<string>"}` (MSGR-18.5-IOS, in
///   exactly that key order — see ContentDocument+Nickname.swift).
///
/// Every field is required (none is nullable); acis are lowercase UUIDs. Each travels ONLY inside an own-account
/// envelope of type `sync` (LibSignalClient ciphertext) and is honoured nowhere else; a client that predates it
/// decodes it to `.unsupported`. A local-only conversation deletion and per-device appearance have no kind.
public extension ContentDocument {
    /// One account-state document (see the extension's list).
    enum AccountState: Equatable, Sendable {
        case readSync(timestamp: Int64, type: ReceiptType, authorAci: String, timestamps: [Int64])
        case deleteSync(timestamp: Int64, target: Target)
        case blockSync(timestamp: Int64, peerAci: String, blocked: Bool)
        case folderSync(timestamp: Int64, folders: [SyncedFolder])
        case privacySync(timestamp: Int64, privacy: SyncedPrivacy)
        /// MSGR-18.5-IOS: this account's private nickname for `peerAci` ("" = removed), see
        /// ContentDocument+Nickname.swift.
        case nicknameSync(timestamp: Int64, peerAci: String, nickname: String)

        /// The wire `kind` of this document (one of `ContentDocument.accountStateKinds`), content-free: what the
        /// MSGR-32.4-IOS UI-test probe may report about a send.
        public var kind: String {
            switch self {
            case .readSync: "readSync"
            case .deleteSync: "deleteSync"
            case .blockSync: "blockSync"
            case .folderSync: "folderSync"
            case .privacySync: "privacySync"
            case .nicknameSync: "nicknameSync"
            }
        }

        /// The change's own time: the batch timestamp it is sent with and the last-writer-wins order key.
        public var timestamp: Int64 {
            switch self {
            case let .readSync(timestamp, _, _, _), let .deleteSync(timestamp, _), let .blockSync(timestamp, _, _),
                 let .folderSync(timestamp, _), let .privacySync(timestamp, _), let .nicknameSync(timestamp, _, _):
                timestamp
            }
        }
    }

    /// The wire kinds of `AccountState`, in the docs' order.
    static let accountStateKinds = ["readSync", "deleteSync", "blockSync", "folderSync", "privacySync", "nicknameSync"]
}

/// The account-state fields of `ContentDocument.Wire`.
extension ContentDocument {
    static func setAccountState(_ state: AccountState, on wire: inout Wire) {
        wire.timestamp = state.timestamp
        switch state {
        case let .readSync(_, type, authorAci, timestamps):
            wire.kind = "readSync"
            wire.type = type.rawValue
            wire.targetAuthorAci = authorAci
            wire.timestamps = timestamps
        case let .deleteSync(_, target):
            wire.kind = "deleteSync"
            wire.targetAuthorAci = target.authorAci
            wire.targetTimestamp = target.timestamp
        case let .blockSync(_, peerAci, blocked):
            wire.kind = "blockSync"
            wire.peerAci = peerAci
            wire.blocked = blocked
        case let .folderSync(_, folders):
            wire.kind = "folderSync"
            wire.folders = folders
        case let .privacySync(_, privacy):
            wire.kind = "privacySync"
            wire.readReceipts = privacy.readReceipts
            wire.typingIndicators = privacy.typingIndicators
            wire.linkPreviews = privacy.linkPreviews
            wire.defaultTimerSeconds = privacy.defaultTimerSeconds
        case let .nicknameSync(_, peerAci, nickname):
            wire.kind = "nicknameSync"
            wire.peerAci = peerAci
            wire.nickname = nickname
        }
    }

    /// `wire`'s account-state document when every field is present and valid; nil (so Unsupported) otherwise.
    static func accountState(in wire: Wire) -> AccountState? {
        guard let timestamp = wire.timestamp else { return nil }
        switch wire.kind {
        case "readSync":
            return readSync(in: wire, at: timestamp)
        case "deleteSync":
            guard let author = wire.targetAuthorAci, isAci(author), let target = wire.targetTimestamp else {
                return nil
            }
            return .deleteSync(timestamp: timestamp, target: Target(timestamp: target, authorAci: author))
        case "blockSync":
            return blockSync(in: wire, at: timestamp)
        case "folderSync":
            guard let folders = wire.folders, AccountStateStore.isValid(folders) else { return nil }
            return .folderSync(timestamp: timestamp, folders: folders)
        case "privacySync":
            return privacySync(in: wire, at: timestamp)
        case "nicknameSync":
            return nicknameSync(in: wire, at: timestamp)
        default:
            return nil
        }
    }

    private static func readSync(in wire: Wire, at timestamp: Int64) -> AccountState? {
        guard let type = wire.type.flatMap(ReceiptType.init(rawValue:)), let author = wire.targetAuthorAci,
              isAci(author), let timestamps = wire.timestamps, !timestamps.isEmpty
        else { return nil }
        return .readSync(timestamp: timestamp, type: type, authorAci: author, timestamps: timestamps)
    }

    private static func blockSync(in wire: Wire, at timestamp: Int64) -> AccountState? {
        guard let peer = wire.peerAci, isAci(peer), let blocked = wire.blocked else { return nil }
        return .blockSync(timestamp: timestamp, peerAci: peer, blocked: blocked)
    }

    private static func privacySync(in wire: Wire, at timestamp: Int64) -> AccountState? {
        guard let readReceipts = wire.readReceipts, let typing = wire.typingIndicators,
              let previews = wire.linkPreviews, let timer = wire.defaultTimerSeconds, timer >= 0
        else { return nil }
        return .privacySync(
            timestamp: timestamp,
            privacy: SyncedPrivacy(
                readReceipts: readReceipts,
                typingIndicators: typing,
                linkPreviews: previews,
                defaultTimerSeconds: timer
            )
        )
    }

    /// A lowercase UUID string (how every aci travels).
    static func isAci(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }
}
