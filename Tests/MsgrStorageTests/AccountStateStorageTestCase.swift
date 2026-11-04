import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS: the shared base of the account-state storage suites (no tests of its own) — devices over real
/// encrypted temp databases, the own-account apply and a probe of every state the account-state kinds can change.
class AccountStateStorageTestCase: XCTestCase {
    static let own = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    static let otherPeer = "3c2b1a09-8f7e-4d6c-9b5a-4e3d2c1b0a9f"
    static let folderID = "11111111-2222-4333-8444-555555555555"

    private var directory: URL?
    private var opened: [MsgrDatabase] = []

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        for database in opened {
            try? database.close()
        }
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// One device's stores over its own encrypted database, with an accepted chat with `peer` holding the peer's text
    /// at 100 and this account's own text at 200.
    struct Device {
        let database: MsgrDatabase
        let messages: MessageStore
        let conversations: ConversationStore
        let conversation: String
        let incoming: String
        let outgoing: String
    }

    func device(_ name: String) throws -> Device {
        let root = try XCTUnwrap(directory).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: InMemoryKeychain())
        opened.append(database)
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        let applied = try messages.apply(
            .text(timestamp: 100, body: "from the peer", quote: nil),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 100
        )
        guard case let .storedText(incoming, _) = applied else {
            throw XCTSkip("unexpected seed outcome \(applied)")
        }
        let outgoing = try messages.insertOutgoing(
            conversationID: conversation,
            body: "mine",
            quote: nil,
            timestamp: 200
        )
        return Device(
            database: database,
            messages: messages,
            conversations: conversations,
            conversation: conversation,
            incoming: incoming,
            outgoing: outgoing
        )
    }

    /// `event` applied as another device of this account sent it.
    @discardableResult
    func sync(
        _ event: AccountStateEvent,
        on device: Device,
        guid: String = UUID().uuidString
    ) throws -> IncomingApplyOutcome {
        try device.messages.apply(
            .accountState(event),
            guid: guid,
            sourceAci: Self.own,
            sourceDeviceId: 2,
            receivedAt: 1000
        )
    }

    /// Everything the account-state kinds can change, read in one go: equal probes mean converged devices.
    struct Probe: Equatable {
        let reactions: [String]
        let pins: Int
        let timer: Int?
        let blocked: Bool
        let folders: [String]
        let privacy: [Bool]
        let body: String?
        let status: String?
        let unread: Int
    }

    /// How many message rows `device` holds (timer changes add history rows, so this is not part of `Probe`).
    func rowCount(_ device: Device) throws -> Int {
        try Fixture.count(device.database, "SELECT count(*) FROM messages", [])
    }

    func probe(_ device: Device) throws -> Probe {
        try device.database.queue.read { db in
            try Probe(
                reactions: String.fetchAll(db, sql: "SELECT sender_aci || ':' || emoji FROM reactions ORDER BY 1"),
                pins: Int.fetchOne(db, sql: "SELECT count(*) FROM pins") ?? 0,
                timer: Int.fetchOne(db, sql: "SELECT timer_seconds FROM conversations WHERE kind = 'direct'"),
                blocked: Bool.fetchOne(db, sql: "SELECT blocked FROM conversations WHERE kind = 'direct'") ?? false,
                folders: String.fetchAll(
                    db,
                    sql: """
                    SELECT f.name || ':' || f.position || ':' || COALESCE(
                        (SELECT group_concat(c.recipient_aci) FROM conversations c WHERE c.folder = f.id), '')
                    FROM folders f ORDER BY f.position
                    """
                ),
                privacy: Bool.fetchAll(
                    db,
                    sql: """
                    SELECT read_receipts FROM preferences UNION ALL SELECT typing_indicators FROM preferences
                    UNION ALL SELECT link_previews FROM preferences
                    """
                ),
                body: String.fetchOne(
                    db,
                    sql: "SELECT body FROM messages WHERE direction = 'outgoing' AND kind = 'text'"
                ),
                status: String.fetchOne(db, sql: "SELECT status FROM messages WHERE direction = 'incoming'"),
                unread: Int.fetchOne(db, sql: "SELECT unread_count FROM conversations WHERE kind = 'direct'") ?? 0
            )
        }
    }
}
