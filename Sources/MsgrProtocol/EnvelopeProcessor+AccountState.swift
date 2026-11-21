import Foundation
import MsgrStorage

/// The apply routing of the linked-device account-state sync (MSGR-7.5-IOS, docs/linked-account-state.md): what an
/// own-device `sync` envelope's document means for storage beyond MSGR-7.3-IOS's `sentSync` text.
///
/// Reached ONLY from `syncContent`, so only for an envelope `process` accepted from this account's own aci AND whose
/// sender's identity key equals this device's (`syncCiphertext` before decrypting a PreKeySignalMessage, the session's
/// identity after a SignalMessage): a foreign aci's `sync` is `.unsupportedEnvelopeType` before decrypting, and a
/// revoked / ghost device (any other identity key) is only recorded — neither can change account state. The same
/// documents in a `prekey` / `ciphertext` envelope (from anyone) are Unsupported rows, never applied.
extension EnvelopeProcessor {
    /// The account-state change `document` carries, or nil (then it is only recorded): a `sentSync` wrapping a
    /// reaction, edit, pin or timer change this account sent to `destinationAci`, or one of the `AccountState` kinds.
    static func accountStateContent(_ document: ContentDocument) -> IncomingContent? {
        switch document {
        case let .sentSync(destinationAci, _, inner):
            sentInteraction(inner, peerAci: destinationAci).map(IncomingContent.accountState)
        case let .accountState(state):
            .accountState(event(state))
        default:
            nil
        }
    }

    /// A nested `sentSync` document as this account's own change in its 1:1 chat with `peerAci`.
    private static func sentInteraction(_ inner: ContentDocument, peerAci: String) -> AccountStateEvent? {
        switch inner {
        // MSGR-23.6-IOS: a story reaction names no message, so its own-device copy is only recorded.
        case let .reaction(timestamp, target, emoji, remove, false):
            .reaction(
                peerAci: peerAci,
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                emoji: emoji,
                remove: remove,
                timestamp: timestamp
            )
        case let .edit(timestamp, targetTimestamp, body):
            .edit(peerAci: peerAci, targetTimestamp: targetTimestamp, body: body, timestamp: timestamp)
        case let .pin(timestamp, target, unpin):
            .pin(
                peerAci: peerAci,
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                unpin: unpin,
                timestamp: timestamp
            )
        case let .timerUpdate(timestamp, seconds):
            .timer(peerAci: peerAci, seconds: seconds, timestamp: timestamp)
        default:
            nil
        }
    }

    private static func event(_ state: ContentDocument.AccountState) -> AccountStateEvent {
        switch state {
        case let .readSync(timestamp, type, authorAci, timestamps):
            .messageState(authorAci: authorAci, timestamps: timestamps, read: type == .read, timestamp: timestamp)
        case let .deleteSync(timestamp, target):
            .delete(
                target: InteractionTarget(timestamp: target.timestamp, authorAci: target.authorAci),
                timestamp: timestamp
            )
        case let .blockSync(timestamp, peerAci, blocked):
            .block(peerAci: peerAci, blocked: blocked, timestamp: timestamp)
        case let .folderSync(timestamp, folders):
            .folders(folders, timestamp: timestamp)
        case let .privacySync(timestamp, privacy):
            .privacy(privacy, timestamp: timestamp)
        case let .nicknameSync(timestamp, peerAci, nickname):
            .nickname(peerAci: peerAci, nickname: nickname, timestamp: timestamp)
        }
    }
}
