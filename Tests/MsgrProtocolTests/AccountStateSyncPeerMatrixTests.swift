import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1, linked peer → phone, the rest of the matrix:
/// - OFFLINE: the phone is away while the peer changes every named state type (`AccountStateRows.peer`); it then
///   catches up through its production DeliveryCoordinator drain, the queue mixing in older conflicting changes
///   (before and after the real ones), replays under new guids and a same-guid duplicate — and a full redelivery
///   changes nothing;
/// - CONCURRENT: for EVERY last-writer-wins kind the phone changes the state locally through its production path while
///   the peer changes the same key: the peer's change stamped earlier loses, the one stamped later wins.
final class AccountStateSyncPeerMatrixTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnOfflinePhoneDrainsEveryNamedStateTypeWithStaleReplayedAndDuplicateEnvelopes() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let bob = account.bob.aci
        let rows = try await AccountStateRows.peer(account)
        let before = try AccountStateFixture.probe(phone, bob: bob)

        // The phone is offline: the peer's every change waits in the relay's queue.
        var early: [IncomingEnvelope] = []
        var real: [IncomingEnvelope] = []
        var replays: [IncomingEnvelope] = []
        var late: [IncomingEnvelope] = []
        for row in rows {
            if let older = row.older {
                try await early.append(AccountStateFixture.peerSends(older, timestamp: row.timestamp, in: account))
            }
            try await real.append(AccountStateFixture.peerSends(row.document, timestamp: row.timestamp, in: account))
        }
        for row in rows {
            try await replays.append(
                AccountStateFixture.peerSends(row.document, timestamp: row.timestamp, in: account)
            )
            if let stale = AccountStateFixture.olderConflict(row.document, at: row.timestamp - 100) {
                try await late.append(AccountStateFixture.peerSends(stale, timestamp: row.timestamp, in: account))
            }
        }
        // reaction, edit, pin, timer, block, folders, privacy — and late, also the unblock.
        XCTAssertEqual(early.count, 7, "a last-writer-wins kind has no stale change in the queue")
        XCTAssertEqual(late.count, 8, "a last-writer-wins kind has no late stale change in the queue")
        let queue = early + real + replays + late + [real[0]]
        let third = queue.count / 3
        try phone.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page(Array(queue.prefix(third)), more: true),
            DeliveryFixture.page(Array(queue.dropFirst(third).prefix(third)), more: true),
            DeliveryFixture.page(Array(queue.dropFirst(2 * third)), more: false),
            DeliveryFixture.page(queue, more: false)
        )
        for envelope in queue {
            phone.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let coordinator = try DeliveryFixture.coordinator(phone)

        _ = try await coordinator.drain()

        let caughtUp = try AccountStateFixture.probe(phone, bob: bob)
        XCTAssertNotEqual(caughtUp, before)
        // Two rows are superseded by later ones of the same inventory: read follows delivered, unblock follows block.
        for row in rows where !["delivered state", "block"].contains(row.name) {
            XCTAssertTrue(row.holds(caughtUp), "\(row.name) did not survive the catch-up: \(caughtUp)")
        }
        XCTAssertEqual(Set(DeliveryFixture.deletedGuids(phone)), Set(queue.map(\.guid)), "every envelope was acked")
        XCTAssertEqual(try phone.batches(to: bob).count, 2, "the catch-up sent Bob something")
        let stateRows = try AccountStateFixture.stateRows(phone)

        // A crash before the acks: the whole queue again.
        _ = try await coordinator.drain()

        XCTAssertEqual(try AccountStateFixture.probe(phone, bob: bob), caughtUp)
        XCTAssertEqual(try AccountStateFixture.stateRows(phone), stateRows, "a redelivered change applied twice")
    }

    /// One last-writer-wins kind: the phone's local production change, then the peer's conflicting change to the same
    /// key stamped `stamp` (earlier: must lose; later: must win).
    private struct Race {
        let name: String
        let local: () async throws -> Void
        let peer: (Int64) -> ContentDocument
        let phoneWins: (AccountStateFixture.Probe) -> Bool
        let peerWins: (AccountStateFixture.Probe) -> Bool
        /// The earlier stamp when a minute ago is not allowed (an edit older than its message is dropped content).
        var earlier: Int64?
    }

    // swiftlint:disable:next function_body_length
    func testEveryLastWriterWinsKindChangedOnBothDevicesConcurrentlyResolvesByTheOrderingRule() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let bob = account.bob.aci
        try await phone.sender.sendText(conversationID: account.phoneChat, body: "mine")
        let mine = try AccountStateFixture.messageID(phone, body: "mine")
        let first = try XCTUnwrap(AccountStateFixture.query(phone) { db in
            try Int64.fetchOne(db, sql: "SELECT timestamp FROM messages WHERE id = ?", arguments: [mine])
        })
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let requests = ConversationRequestActions(
            client: phone.server.client, messages: phone.messages, conversations: phone.conversations,
            sender: phone.sender
        )
        let preferences = PreferencesStore(database: phone.database)
        let bobMessage = ContentDocument.Target(timestamp: LinkedAccount.bobTimestamp, authorAci: bob)
        let ownMessage = ContentDocument.Target(timestamp: first, authorAci: phone.aci)
        let desk = SyncedFolder(
            id: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", name: "Desk", memberAcis: [bob], memberGroupIds: []
        )
        let deskPrivacy = SyncedPrivacy(
            readReceipts: true, typingIndicators: false, linkPreviews: true, defaultTimerSeconds: 300
        )
        func sent(_ stamp: Int64, _ inner: ContentDocument) -> ContentDocument {
            .sentSync(destinationAci: bob, timestamp: stamp, content: inner)
        }

        let races: [Race] = [
            Race(
                name: "reaction",
                local: {
                    try await phone.sender.sendReaction(
                        conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "❤️", remove: false
                    )
                },
                peer: { sent($0, .reaction(timestamp: $0, target: bobMessage, emoji: "🎉", remove: false)) },
                phoneWins: { $0.ownReactions == ["\(LinkedAccount.bobTimestamp):❤️"] },
                peerWins: { $0.ownReactions == ["\(LinkedAccount.bobTimestamp):🎉"] }
            ),
            Race(
                name: "pin",
                local: {
                    try await phone.sender.sendPin(conversationID: account.phoneChat, messageID: mine, unpin: false)
                },
                peer: { sent($0, .pin(timestamp: $0, target: ownMessage, unpin: true)) },
                phoneWins: { $0.pinned == 1 },
                peerWins: { $0.pinned == 0 }
            ),
            Race(
                name: "disappearing timer",
                local: { try await phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 3600) },
                peer: { sent($0, .timerUpdate(timestamp: $0, expireTimerSeconds: 600)) },
                phoneWins: { $0.timer == 3600 },
                peerWins: { $0.timer == 600 }
            ),
            Race(
                name: "folders",
                local: {
                    _ = try phone.conversations.createFolder(name: "Phone")
                    await publisher.publishPending()
                },
                peer: { .accountState(.folderSync(timestamp: $0, folders: [desk])) },
                phoneWins: { $0.folders.count == 1 && $0.folders[0].contains(":Phone:") },
                peerWins: { $0.folders == ["\(desk.id):Desk:0:\(bob)"] }
            ),
            Race(
                name: "privacy toggles",
                local: {
                    var changed = try preferences.read()
                    changed.readReceipts = false
                    try preferences.write(changed)
                    await publisher.publishPending()
                },
                peer: { .accountState(.privacySync(timestamp: $0, privacy: deskPrivacy)) },
                phoneWins: { $0.privacy[0] == false && $0.privacy[1] == true && $0.defaultTimer != 300 },
                peerWins: { $0.privacy == [true, false, true] && $0.defaultTimer == 300 }
            ),
            // After the races above, so the phone's edit is stamped well after its message (`first + 1` is older).
            Race(
                name: "edit",
                local: {
                    try await phone.sender.sendEdit(
                        conversationID: account.phoneChat, messageID: mine, body: "on phone"
                    )
                },
                peer: { sent($0, .edit(timestamp: $0, targetTimestamp: first, body: "on desktop \($0)")) },
                phoneWins: { $0.outgoingBodies == ["\(first):on phone"] },
                peerWins: { $0.outgoingBodies.count == 1 && $0.outgoingBodies[0].hasPrefix("\(first):on desktop") },
                earlier: first + 1
            ),
            Race(
                name: "block",
                local: { try await requests.block(conversationID: account.phoneChat) },
                peer: { .accountState(.blockSync(timestamp: $0, peerAci: bob, blocked: false)) },
                phoneWins: { $0.blocked },
                peerWins: { !$0.blocked }
            ),
        ]

        for race in races {
            try await race.local()
            let local = try AccountStateFixture.probe(phone, bob: bob)
            XCTAssertTrue(race.phoneWins(local), "\(race.name): the phone's own change did not land: \(local)")
            XCTAssertFalse(race.peerWins(local), "\(race.name): the peer's value already held: the race pins nothing")
            let now = Int64(Date().timeIntervalSince1970 * 1000)

            let stale = race.peer(race.earlier ?? now - 60000)
            let earlier = try await AccountStateFixture.peerSends(stale, timestamp: now, in: account)
            let lost = try await phone.processor.process(earlier)

            XCTAssertEqual(lost, .applied(.ignored), "\(race.name): the peer's earlier change beat the phone's")
            XCTAssertEqual(try AccountStateFixture.probe(phone, bob: bob), local, "\(race.name) changed")

            let later = try await AccountStateFixture.peerSends(race.peer(now + 60000), timestamp: now, in: account)
            let won = try await phone.processor.process(later)

            XCTAssertNotEqual(won, .applied(.ignored), "\(race.name): the peer's later change lost")
            let settled = try AccountStateFixture.probe(phone, bob: bob)
            XCTAssertTrue(race.peerWins(settled), "\(race.name): the later change did not win: \(settled)")
        }
    }
}
