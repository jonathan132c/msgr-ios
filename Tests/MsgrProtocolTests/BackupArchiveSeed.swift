import Foundation
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// The deterministic secure-backup store MSGR-9.4-IOS's archive tests seed into a real encrypted temp database:
/// 50 messages over four conversations, of which exactly five are excluded — two carrying an active timer under one
/// day (insert-derived `exclude_from_backup`), two view-once photos, and one in a chat whose timer is under one day —
/// and two carry full attachment pointers. Every id, timestamp and key is fixed, so the archive's lines are too
/// (the committed fixture Tests/Fixtures/backup-archive-v1.jsonl is this store's archive).
enum BackupArchiveSeed {
    static let localAci = "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d"
    static let ana = "2a1f6c0e-8d4b-4c3a-9e7f-5b6a1d2c3e4f"
    static let bo = "4b2c7d1e-9a5f-4d6b-8e0c-1f2a3b4c5d6e"
    static let cy = "5c3d8e2f-0b6a-4e7c-9f1d-2a3b4c5d6e7f"
    static let dee = "6d4e9f3a-1c7b-4f8d-8a2e-3b4c5d6e7f80"
    static let createdAt: Int64 = 1_760_000_000_000
    static let base: Int64 = 1_700_000_000_000

    static let seeded = 50
    static let excluded = 5
    static let archivedMessages = 45
    static let conversations = ["c-ana", "c-short", "c-team", ConversationStore.noteToSelfID]

    /// The body of an excluded message and the text a later reply quotes from it: must appear nowhere in an archive.
    static let secret = "TOP-SECRET-excluded-words"

    /// The two pointer attachment ids.
    static let pointerIDs = ["5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", "6c1f5d2b-3a4e-4f7b-8c9d-8e2f1a3b4c5d"]

    /// Opens a fresh encrypted database in `directory` and seeds it.
    static func database(in directory: URL, keychain: InMemoryKeychain = InMemoryKeychain()) throws -> MsgrDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName, isDirectory: false),
            keychain: keychain
        )
        try seed(database)
        return database
    }

    static func seed(_ database: MsgrDatabase) throws {
        let conversations = ConversationStore(database: database)
        let messages = MessageStore(database: database)
        try conversations.ensureNoteToSelf()
        try conversations.insertConversation(NewConversation(
            id: "c-ana", kind: .direct, title: "Ana", recipientAci: ana, pinned: true, timerSeconds: 0
        ))
        try conversations.insertConversation(NewConversation(
            id: "c-team", kind: .group, title: "Team", timerSeconds: 0
        ))
        try conversations.insertConversation(NewConversation(
            id: "c-short", kind: .direct, title: "Dee", recipientAci: dee, timerSeconds: 3599
        ))
        var count = 0
        try seedAna(conversations, messages, count: &count)
        for index in 0 ..< 15 {
            try conversations.insertMessage(NewMessage(
                id: "team-\(index)",
                conversationID: "c-team",
                timestamp: base + 100_000 + Int64(index) * 1000,
                body: "Team note \(index)",
                senderAci: index.isMultiple(of: 2) ? bo : cy,
                direction: .incoming,
                status: .read
            ))
            count += 1
        }
        for index in 0 ..< 4 {
            let id = try messages.insertOutgoing(
                conversationID: ConversationStore.noteToSelfID,
                body: "Reminder \(index)",
                quote: nil,
                timestamp: base + 200_000 + Int64(index) * 1000
            )
            try messages.markSent(messageID: id)
            count += 1
        }
        // Excluded 5 of 5: the chat's own timer is under one day.
        try conversations.insertMessage(NewMessage(
            id: "short-0", conversationID: "c-short", timestamp: base + 300_000, body: "gone soon", senderAci: dee
        ))
        count += 1
        precondition(count == seeded, "the seed must hold exactly \(seeded) messages")
    }

    /// Ana's 30 messages: alternating incoming / outgoing, four exclusions, two pointers, a quote of an excluded
    /// message, reactions and pins.
    private static func seedAna(_ conversations: ConversationStore, _ messages: MessageStore, count: inout Int) throws {
        var ownIDs: [Int: String] = [:]
        for index in 0 ..< 30 {
            let timestamp = base + Int64(index) * 1000
            switch index {
            case 5, 6:
                // Excluded 1-2 of 5: a message timer under one day (the insert derives exclude_from_backup).
                try conversations.insertMessage(NewMessage(
                    id: "ana-\(index)", conversationID: "c-ana", timestamp: timestamp,
                    body: index == 5 ? secret : "brief \(index)", senderAci: ana, direction: .incoming,
                    status: .read, expireTimerSeconds: index == 5 ? 3599 : 60
                ))
            case 7, 9:
                // Excluded 3-4 of 5: view-once photos.
                try messages.insertOutgoingAttachment(
                    conversationID: "c-ana", body: nil, attachments: [photo(id: nil, viewOnce: true)],
                    timestamp: timestamp
                )
            case 10, 11:
                // The two pointers: files whose rows still hold their transport key, nonce and object id.
                ownIDs[index] = try messages.insertOutgoingAttachment(
                    conversationID: "c-ana", body: index == 10 ? "photo" : nil,
                    attachments: [photo(id: pointerIDs[index - 10], viewOnce: false)], timestamp: timestamp
                )
            case 8:
                // Archived, but its quote of the excluded message 5 must carry no text.
                try conversations.insertMessage(NewMessage(
                    id: "ana-8", conversationID: "c-ana", timestamp: timestamp, body: "what did you mean?",
                    senderAci: ana, direction: .incoming, status: .read, quoteTimestamp: base + 5000,
                    quoteAuthorAci: ana, quoteText: secret
                ))
            default:
                if index.isMultiple(of: 2) {
                    try conversations.insertMessage(NewMessage(
                        id: "ana-\(index)", conversationID: "c-ana", timestamp: timestamp,
                        body: "Ana says \(index)", senderAci: ana, direction: .incoming, status: .read
                    ))
                } else {
                    let quote = index == 3
                        ? QuoteReference(timestamp: base + 2000, authorAci: ana, text: "Ana says 2") : nil
                    let id = try messages.insertOutgoing(
                        conversationID: "c-ana", body: "I say \(index)", quote: quote, timestamp: timestamp
                    )
                    try messages.markSent(messageID: id)
                    ownIDs[index] = id
                }
            }
            count += 1
        }
        try seedInteractions(messages, ownFirst: XCTUnwrap(ownIDs[1]))
    }

    /// Reactions on Ana's 0, this device's 1 and the excluded 6; pins on 2 and the excluded 6.
    private static func seedInteractions(_ messages: MessageStore, ownFirst: String) throws {
        for id in ["ana-0", ownFirst, "ana-6"] {
            try messages.recordOwnReaction(
                messageID: id, emoji: "👍", remove: false, localAci: localAci, at: base + 50000
            )
        }
        for id in ["ana-2", "ana-6"] {
            try messages.recordOwnPin(messageID: id, unpin: false, at: base + 60000)
        }
    }

    static func photo(id: String?, viewOnce: Bool) -> NewAttachment {
        NewAttachment(
            remoteID: id,
            contentType: "image/jpeg",
            size: 48213,
            width: 1600,
            height: 1200,
            viewOnce: viewOnce,
            digest: Data(repeating: 0x33, count: 32),
            transportKey: id == nil ? nil : Data(repeating: 0x11, count: 32),
            transportNonce: id == nil ? nil : Data(repeating: 0x22, count: 12),
            state: .pending
        )
    }

    /// The vector archive key of docs/secure-backups.md (`3e05…9d7d`) and the fixture's base nonce (0x55 × 12).
    static let archiveKey = Data([
        0x3E, 0x05, 0x2C, 0x88, 0x46, 0x16, 0x80, 0x18, 0x65, 0xE1, 0x0B, 0x43, 0xE2, 0x6B, 0x18, 0xF2,
        0xC3, 0x2D, 0x3C, 0x4E, 0xE3, 0xFA, 0x1E, 0xF2, 0xB6, 0xA5, 0xB3, 0x6D, 0xE2, 0x08, 0x9D, 0x7D,
    ])
    static let nonce = Data(repeating: 0x55, count: 12)
    static let sealing = BackupArchive.Sealing(archiveKey: archiveKey, nonce: nonce)
}
