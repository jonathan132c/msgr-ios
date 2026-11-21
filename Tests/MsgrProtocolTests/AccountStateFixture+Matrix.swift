import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1's duplicate / replay / concurrent / offline matrix: the helpers that let a phone → peer test REPLAY
/// a production change under a new guid (the phone's own fan-out re-encrypting the exact document it sent) and race it
/// with an OLDER conflicting change to the same state key.
extension AccountStateFixture {
    /// The `sync` envelopes `act` makes the phone send device 2, each with the document the tap (device 3) decrypted
    /// from the same batch. Needs `account(in:tap: true)`.
    static func phoneEmissions(
        _ account: LinkedAccount,
        _ act: () async throws -> Void
    ) async throws -> [PhoneEmission] {
        let before = try account.phone.batches(to: account.phone.aci).count
        try await act()
        return try account.phone.batches(to: account.phone.aci).dropFirst(before).map { batch in
            try PhoneEmission(
                envelope: MessagingFixture.envelope(batch, from: account.phone, toDevice: 2),
                document: tapRead(batch, in: account)
            )
        }
    }

    /// The tap's plaintext for its entry of one phone batch, decrypted with LibSignalClient over the tap's own store.
    static func tapRead(_ batch: OutgoingMessageBatch, in account: LinkedAccount) throws -> ContentDocument {
        let tap = try XCTUnwrap(account.tap, "the account was built without a tap")
        let message = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == 3 }, "the tap got no entry")
        let source = try ProtocolAddress(name: account.phone.aci, deviceId: 1)
        let local = try ProtocolAddress(name: tap.aci, deviceId: 3)
        let store = tap.party.store
        let plaintext = try store.withTransaction { context -> Data in
            if let preKey = try? PreKeySignalMessage(bytes: message.content) {
                return try signalDecryptPreKey(
                    message: preKey,
                    from: source,
                    localAddress: local,
                    sessionStore: store,
                    identityStore: store,
                    preKeyStore: store,
                    signedPreKeyStore: store,
                    kyberPreKeyStore: store,
                    context: context
                )
            }
            return try signalDecrypt(
                message: SignalMessage(bytes: message.content),
                from: source,
                to: local,
                sessionStore: store,
                identityStore: store,
                context: context
            )
        }
        return ContentDocument.decode(ContentPadding.unpad(plaintext))
    }

    /// The phone's production fan-out (`submitSync`) sends `document` again: a fresh encryption, so the relay hands
    /// device 2 a NEW guid. Returns that envelope.
    static func phoneResends(
        _ document: ContentDocument,
        timestamp: Int64,
        in account: LinkedAccount
    ) async throws -> IncomingEnvelope {
        let sent = try await account.phone.sender.submitSync(encoded: document.encoded(), timestamp: timestamp)
        XCTAssertTrue(sent, "the phone had no other device to resend to")
        let batch = try XCTUnwrap(account.phone.batches(to: account.phone.aci).last)
        return try MessagingFixture.envelope(batch, from: account.phone, toDevice: 2)
    }

    /// The ordering timestamp of an account-state document (nil for anything else).
    static func stamp(of document: ContentDocument) -> Int64? {
        switch document {
        case let .sentSync(_, timestamp, _): timestamp
        case let .accountState(state): state.timestamp
        default: nil
        }
    }

    /// The conflicting changes for `emitted`, every one stamped `margin` ms before the OLDEST of them — so each loses
    /// to every real change of the batch whichever order they arrive in.
    static func olderConflicts(_ emitted: [ContentDocument], margin: Int64) -> [ContentDocument] {
        guard let oldest = emitted.compactMap(stamp(of:)).min() else { return [] }
        return emitted.compactMap { olderConflict($0, at: oldest - margin) }
    }

    /// A change to the SAME state key as `document`, stamped `older` and with a different value — for the
    /// last-writer-wins kinds; nil for the forward-only / once kinds (a sent text, read / delivered state, a delete).
    static func olderConflict(_ document: ContentDocument, at older: Int64) -> ContentDocument? {
        switch document {
        case let .sentSync(destination, _, inner):
            olderInteraction(inner, at: older).map {
                .sentSync(destinationAci: destination, timestamp: older, content: $0)
            }
        case let .accountState(state):
            olderState(state, at: older).map(ContentDocument.accountState)
        default:
            nil
        }
    }

    private static func olderInteraction(_ inner: ContentDocument, at older: Int64) -> ContentDocument? {
        switch inner {
        case let .reaction(_, target, emoji, _, _):
            .reaction(timestamp: older, target: target, emoji: emoji == "👎" ? "🙃" : "👎", remove: false)
        case let .edit(_, targetTimestamp, _):
            .edit(timestamp: older, targetTimestamp: targetTimestamp, body: "stale edit \(older)")
        case let .pin(_, target, unpin):
            .pin(timestamp: older, target: target, unpin: !unpin)
        case let .timerUpdate(_, seconds):
            .timerUpdate(timestamp: older, expireTimerSeconds: seconds == 60 ? 120 : 60)
        default:
            nil
        }
    }

    private static func olderState(
        _ state: ContentDocument.AccountState,
        at older: Int64
    ) -> ContentDocument.AccountState? {
        switch state {
        case let .blockSync(_, peerAci, blocked):
            .blockSync(timestamp: older, peerAci: peerAci, blocked: !blocked)
        case let .folderSync(_, folders):
            .folderSync(timestamp: older, folders: folders.isEmpty ? [stale] : [])
        case let .privacySync(_, privacy):
            .privacySync(
                timestamp: older,
                privacy: SyncedPrivacy(
                    readReceipts: !privacy.readReceipts,
                    typingIndicators: !privacy.typingIndicators,
                    linkPreviews: !privacy.linkPreviews,
                    defaultTimerSeconds: privacy.defaultTimerSeconds == 60 ? 120 : 60
                )
            )
        case let .nicknameSync(_, peerAci, nickname):
            // MSGR-18.5-IOS: an older nickname change (strictly-newer rule) must never undo the newer one.
            .nicknameSync(timestamp: older, peerAci: peerAci, nickname: nickname == "Stale" ? "" : "Stale")
        case .readSync, .deleteSync:
            nil
        }
    }

    /// The folder an older folder change invents when the newer one empties the list.
    private static let stale = SyncedFolder(
        id: "ffffffff-eeee-4ddd-8ccc-bbbbbbbbbbbb", name: "Stale", memberAcis: [], memberGroupIds: []
    )
}
