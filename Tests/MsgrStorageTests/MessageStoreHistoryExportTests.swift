import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-7.6-IOS: `MessageStore.historyExport` over the real encrypted database — every text row of every
/// conversation (requests included), system rows left out, and exactly the eligible media: stored, not view-once,
/// an ordinary file, of a message at or after the cutoff (inclusive to the millisecond).
final class MessageStoreHistoryExportTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let cutoff: Int64 = 1_796_112_000_000

    private struct Stores {
        let messages: MessageStore
        let conversations: ConversationStore
    }

    private func stores() throws -> Stores {
        let party = try Fixture.party(name: "phone", in: XCTUnwrap(directory))
        let stores = Stores(
            messages: MessageStore(database: party.database),
            conversations: ConversationStore(database: party.database)
        )
        try stores.conversations.insertConversation(
            NewConversation(id: "c1", kind: .direct, title: "Ana", recipientAci: "peer-1")
        )
        try stores.conversations.insertConversation(
            NewConversation(id: "c2", kind: .direct, title: nil, recipientAci: "peer-2", isMessageRequest: true)
        )
        return stores
    }

    private static func file(_ name: String) -> AttachmentLocalFile {
        AttachmentLocalFile(
            fileID: name,
            key: Data(repeating: 1, count: 32),
            nonce: Data(repeating: 2, count: 12)
        )
    }

    @discardableResult
    private static func media(
        _ stores: Stores,
        at timestamp: Int64,
        viewOnce: Bool = false,
        state: AttachmentState = .stored
    ) throws -> String {
        try stores.messages.insertOutgoingAttachment(
            conversationID: "c1",
            body: "caption",
            attachments: [
                NewAttachment(
                    remoteID: nil,
                    contentType: "image/jpeg",
                    size: 10,
                    viewOnce: viewOnce,
                    digest: Data(count: 32),
                    localFile: state == .stored ? file(UUID().uuidString.lowercased()) : nil,
                    state: state
                ),
            ],
            timestamp: timestamp
        )
    }

    func testEveryTextRowIsExportedOldestFirstAndSystemRowsAreNot() throws {
        let stores = try stores()
        try stores.conversations.insertMessage(NewMessage(id: "m2", conversationID: "c2", timestamp: 20, body: "b"))
        try stores.conversations.insertMessage(NewMessage(id: "m1", conversationID: "c1", timestamp: 10, body: "a"))
        try stores.conversations.insertMessage(
            NewMessage(
                id: "s1",
                conversationID: "c1",
                timestamp: 15,
                body: nil,
                kind: .system,
                systemType: .unsupported
            )
        )

        let export = try stores.messages.historyExport(mediaCutoff: Self.cutoff)

        XCTAssertEqual(export.messages.map(\.id), ["m1", "m2"], "a message request's text is carried too")
        XCTAssertEqual(export.conversations.map(\.id), ["c1", "c2"])
        XCTAssertEqual(export.conversations.first?.peerAci, "peer-1")
        XCTAssertNil(export.conversations.last?.title)
        XCTAssertEqual(export.mediaCutoff, Self.cutoff)
    }

    func testOnlyStoredOrdinaryFilesAtOrAfterTheCutoffAreExported() throws {
        let stores = try stores()
        try Self.media(stores, at: Self.cutoff - 1)
        let atCutoff = try Self.media(stores, at: Self.cutoff)
        try Self.media(stores, at: Self.cutoff + 1, viewOnce: true)
        try Self.media(stores, at: Self.cutoff + 2, state: .pending)
        try Self.media(stores, at: Self.cutoff + 3, state: .failed)
        try Self.media(stores, at: Self.cutoff + 4, viewOnce: true, state: .consumed)
        let later = try Self.media(stores, at: Self.cutoff + 5)
        let thumbnail = NewAttachment(
            remoteID: nil,
            contentType: "image/png",
            size: 1,
            digest: Data(),
            localFile: Self.file(UUID().uuidString.lowercased()),
            state: .stored
        )
        try stores.messages.write { db in
            try MessageStore.insertAttachments(
                db,
                messageID: later,
                [thumbnail],
                role: MessageStore.linkPreviewRole,
                firstPosition: 1
            )
        }

        let export = try stores.messages.historyExport(mediaCutoff: Self.cutoff)

        XCTAssertEqual(export.media.map(\.messageID), [atCutoff, later], "inclusive cutoff, eligible files only")
        XCTAssertEqual(export.media.map(\.position), [0, 0], "never the link preview's thumbnail")
        XCTAssertEqual(export.messages.count, 7, "every attachment message is still a text entry")
    }

    /// A disappearing message never reaches the linked device: the archive has no timer, so a timed row there would be
    /// permanent. Counting down, waiting for its read, already expired but not yet swept: all stay on the phone, and
    /// so do their files. A timer of 0 (Off) is an ordinary message.
    func testDisappearingMessagesAndTheirMediaAreNotExported() throws {
        let stores = try stores()
        let future = Self.cutoff + 86_400_000
        try stores.conversations.insertMessage(
            NewMessage(id: "plain", conversationID: "c1", timestamp: 10, body: "a")
        )
        try stores.conversations.insertMessage(
            NewMessage(id: "off", conversationID: "c1", timestamp: 11, body: "b", expireTimerSeconds: 0)
        )
        try stores.conversations.insertMessage(
            NewMessage(
                id: "unread",
                conversationID: "c1",
                timestamp: 12,
                body: "c",
                senderAci: "peer-1",
                direction: .incoming,
                expireTimerSeconds: 3600,
                expiresAt: nil
            )
        )
        try stores.conversations.insertMessage(
            NewMessage(
                id: "counting",
                conversationID: "c1",
                timestamp: 13,
                body: "d",
                expireTimerSeconds: 3600,
                expiresAt: future
            )
        )
        try stores.conversations.insertMessage(
            NewMessage(id: "expired", conversationID: "c1", timestamp: 14, body: "e", expiresAt: 15)
        )
        let kept = try Self.media(stores, at: Self.cutoff)
        let timed = try Self.media(stores, at: Self.cutoff + 1)
        try stores.messages.write { db in
            try db.execute(
                sql: "UPDATE messages SET expire_timer_seconds = 3600, expires_at = ? WHERE id = ?",
                arguments: [future, timed]
            )
        }

        let export = try stores.messages.historyExport(mediaCutoff: Self.cutoff)

        XCTAssertEqual(export.messages.map(\.id), ["plain", "off", kept], "no timed row is carried")
        XCTAssertEqual(export.media.map(\.messageID), [kept], "nor a timed message's file")
    }

    /// MSGR-2.12-IOS: a direct conversation titled only by the address-book name of the contact the user picked
    /// (`peer_profiles.contact_name`) is exported with no title — that name never leaves the phone, the same rule the
    /// linked initial-state snapshot applies. A title the profile name or the username resolves to is kept.
    private struct Peer {
        let id: String
        let aci: String
        let title: String
        let name: String?
        let username: String?
        let contactName: String
    }

    func testAContactNameOnlyTitleIsNotExported() throws {
        let stores = try stores()
        let peers = [
            Peer(
                id: "contact",
                aci: "00000000-0000-4000-8000-000000000001",
                title: "Grandma Rose",
                name: nil,
                username: nil,
                contactName: "Grandma Rose"
            ),
            Peer(
                id: "profile",
                aci: "00000000-0000-4000-8000-000000000002",
                title: "Bea",
                name: "Bea",
                username: nil,
                contactName: "Address Book"
            ),
            Peer(
                id: "username",
                aci: "00000000-0000-4000-8000-000000000003",
                title: "cara.42",
                name: nil,
                username: "cara.42",
                contactName: "Address Book"
            ),
        ]
        for peer in peers {
            try stores.conversations.insertConversation(
                NewConversation(id: peer.id, kind: .direct, title: peer.title, recipientAci: peer.aci)
            )
        }
        try stores.messages.write { db in
            for peer in peers {
                try db.execute(
                    sql: "INSERT INTO peer_profiles (aci, name, username, contact_name) VALUES (?, ?, ?, ?)",
                    arguments: [peer.aci, peer.name, peer.username, peer.contactName]
                )
            }
        }

        let titles = try Dictionary(
            uniqueKeysWithValues: stores.messages.historyExport(mediaCutoff: Self.cutoff).conversations
                .map { ($0.id, $0.title) }
        )

        XCTAssertEqual(titles["contact"], .some(nil), "the address-book name left the phone")
        XCTAssertEqual(titles["profile"], "Bea")
        XCTAssertEqual(titles["username"], "cara.42")
        XCTAssertEqual(titles["c1"], "Ana", "a title with no peer profile row is kept")
    }

    func testTheCoreRuleMatchesTheBoundary() {
        XCTAssertEqual(HistoryTransferRules.mediaCutoff(linkSessionStart: 1_800_000_000_000), Self.cutoff)
        XCTAssertTrue(HistoryTransferRules.includesMedia(messageTimestamp: Self.cutoff, cutoff: Self.cutoff))
        XCTAssertFalse(HistoryTransferRules.includesMedia(messageTimestamp: Self.cutoff - 1, cutoff: Self.cutoff))
        XCTAssertTrue(HistoryTransferRules.isEligibleMedia(state: "stored", viewOnce: false, role: "file"))
        XCTAssertFalse(HistoryTransferRules.isEligibleMedia(state: "stored", viewOnce: true, role: "file"))
        XCTAssertFalse(HistoryTransferRules.isEligibleMedia(state: "failed", viewOnce: false, role: "file"))
        XCTAssertFalse(HistoryTransferRules.isEligibleMedia(state: "stored", viewOnce: false, role: "linkPreview"))
    }
}
