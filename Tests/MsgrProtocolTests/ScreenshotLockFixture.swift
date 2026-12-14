import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Shared setup for the MSGR-33.16-IOS suites: put one party's chat with a peer into the locked or unlocked state the
/// production rule reads (the peer's requirement + this device's Block screenshots), and read back what a peer's device
/// would decrypt of everything a party submitted to it.
enum ScreenshotLockFixture {
    /// `party`'s Block screenshots preference, written the way the Privacy row writes it.
    static func setBlockScreenshots(_ on: Bool, in party: MessagingParty) throws {
        let preferences = PreferencesStore(database: party.database)
        var current = try preferences.read()
        current.blockScreenshots = on
        try preferences.write(current)
    }

    /// The peer's screenshot requirement of `party`'s chat, applied as the production receive path applies it.
    static func setPeerRequirement(
        _ on: Bool,
        of peer: MessagingParty,
        in party: MessagingParty,
        at timestamp: Int64 = 1
    ) throws {
        try party.messages.applyScreenshotPolicy(
            peerAci: peer.aci, on: on, timestamp: timestamp, guid: UUID().uuidString, receivedAt: 1
        )
    }

    /// Makes `party`'s chat with `peer` locked (`true`) or unlocked: the peer requires blocking, and Block screenshots
    /// is off (locked) or on (unlocked).
    static func lock(_ locked: Bool, in party: MessagingParty, peer: MessagingParty) throws {
        try setPeerRequirement(true, of: peer, in: party)
        try setBlockScreenshots(!locked, in: party)
    }

    /// Every document `receiver`'s device 1 decrypts from the batches `sender` submitted to it, in order. Each is a
    /// `prekey` message until the receiver has answered, then a plain one; decrypted once and in order (decrypting
    /// advances the ratchet).
    static func documents(sentBy sender: MessagingParty, to receiver: MessagingParty) throws -> [ContentDocument] {
        try sender.batches(to: receiver.aci).map { batch in
            let entry = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == receiver.deviceId })
            let from = try ProtocolAddress(name: sender.aci, deviceId: UInt32(sender.deviceId))
            let padded: Data
            switch entry.type {
            case "prekey":
                padded = try signalDecryptPreKey(
                    message: PreKeySignalMessage(bytes: entry.content),
                    from: from,
                    localAddress: ProtocolAddress(name: receiver.aci, deviceId: UInt32(receiver.deviceId)),
                    sessionStore: receiver.party.store,
                    identityStore: receiver.party.store,
                    preKeyStore: receiver.party.store,
                    signedPreKeyStore: receiver.party.store,
                    kyberPreKeyStore: receiver.party.store,
                    context: NullContext()
                )
            case "ciphertext":
                // The receiver already answered this sender (a session in both directions): a plain message.
                padded = try signalDecrypt(
                    message: SignalMessage(bytes: entry.content),
                    from: from,
                    to: ProtocolAddress(name: receiver.aci, deviceId: UInt32(receiver.deviceId)),
                    sessionStore: receiver.party.store,
                    identityStore: receiver.party.store,
                    context: NullContext()
                )
            default:
                throw XCTSkip("unexpected envelope type \(entry.type)")
            }
            XCTAssertEqual(padded.count % 160, 0, "padded to a 160-byte multiple")
            return ContentDocument.decode(ContentPadding.unpad(padded))
        }
    }

    /// The `screenshotLock` documents among `documents`, as `(locked, timestamp)`.
    static func locks(_ documents: [ContentDocument]) -> [(locked: Bool, timestamp: Int64)] {
        documents.compactMap { document in
            if case let .screenshotLock(locked, timestamp) = document {
                return (locked, timestamp)
            }
            return nil
        }
    }
}
