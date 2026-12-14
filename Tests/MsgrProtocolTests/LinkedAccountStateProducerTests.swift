import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS AC1 / AC2, linked iPad -> phone: every account-state category made on the iPad through its
/// PRODUCTION path (`MessageSender`, `ReadReceiptCoordinator`, `ConversationRequestActions`, and the store-queued
/// deletion / folder / privacy / nickname through `AccountStatePublisher`) goes to the phone as exactly one own-aci
/// `sync` batch addressed to device 1 — with no `GET /v1/devices` — which the phone's production processor decrypts
/// and applies. Red against the pre-fix code, where `otherOwnDevices` was `[]` on a linked device (nothing was sent
/// and the publisher dropped its queue as `.notNeeded`).
final class LinkedAccountStateProducerTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The `sync` envelopes `act` makes the iPad send the phone (one per own-aci batch), each already asserted to be
    /// one `sync` entry addressed to device 1.
    private func ipadEmits(
        _ account: LinkedAccount,
        _ act: () async throws -> Void
    ) async throws -> [IncomingEnvelope] {
        let ipad = account.peer
        let before = try ipad.batches(to: account.phone.aci).count
        try await act()
        let batches = try Array(ipad.batches(to: account.phone.aci).dropFirst(before))
        for batch in batches {
            XCTAssertEqual(
                batch.messages.map(\.destinationDeviceId),
                [1],
                "the batch was not addressed to the phone only"
            )
            XCTAssertEqual(batch.messages.map(\.type), ["sync"])
        }
        return try batches.map { try MessagingFixture.envelope($0, from: ipad, toDevice: 1) }
    }

    /// The phone's production processor applies every envelope; each must change something.
    private func phoneApplies(_ envelopes: [IncomingEnvelope], _ account: LinkedAccount, _ name: String) async throws {
        XCTAssertFalse(envelopes.isEmpty, "\(name): the iPad sent the phone nothing")
        for envelope in envelopes {
            let outcome = try await account.phone.processor.process(envelope)
            XCTAssertNotEqual(outcome, .applied(.ignored), "\(name) was not applied on the phone")
        }
    }

    private func neverListedDevices(_ account: LinkedAccount) {
        XCTAssertEqual(
            account.peer.server.requests(AccountStateFixture.getDevices).count,
            0,
            "a linked device listed devices"
        )
    }

    // swiftlint:disable:next function_body_length
    func testEveryCategoryMadeOnTheIPadReachesThePhoneAsOneSyncBatchAndConverges() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let (ipad, phone, bob) = (account.peer, account.phone, account.bob.aci)
        let carol = try MessagingFixture.party("carol", in: XCTUnwrap(directory))
        try await MessagingFixture.connect(ipad, to: carol, upload: MessagingFixture.publish(carol))
        for device in [phone, ipad] {
            try device.messages.apply(
                .text(timestamp: LinkedAccount.bobTimestamp + 5, body: "hi from carol", quote: nil),
                guid: UUID().uuidString, sourceAci: carol.aci, sourceDeviceId: 1, receivedAt: 2
            )
        }
        let carolChat = try XCTUnwrap(AccountStateFixture.query(ipad) { db in
            try String.fetchOne(db, sql: "SELECT id FROM conversations WHERE recipient_aci = ?", arguments: [carol.aci])
        })
        let publisher = AccountStatePublisher(sender: ipad.sender, store: AccountStateStore(database: ipad.database))
        let baseline = await publisher.publishPending()
        XCTAssertEqual(baseline, 0, "the first look published something it should only stamp")
        let requests = ConversationRequestActions(
            client: ipad.server.client, messages: ipad.messages, conversations: ipad.conversations, sender: ipad.sender
        )
        let preferences = PreferencesStore(database: ipad.database)
        typealias Holds = (AccountStateFixture.Probe) -> Bool
        func state(_ name: String, _ act: @escaping () async throws -> Void, holds: Holds) async throws {
            let envelopes = try await ipadEmits(account, act)
            try await phoneApplies(envelopes, account, name)
            let applied = try AccountStateFixture.probe(phone, bob: bob)
            XCTAssertTrue(holds(applied), "\(name): the phone holds \(applied)")
        }

        try await state("sent message") {
            try await ipad.sender.sendText(conversationID: account.peerChat, body: "first")
            try await ipad.sender.sendText(conversationID: account.peerChat, body: "second")
        } holds: {
            $0.outgoingBodies.contains { $0.hasSuffix(":first") } && $0.outgoingBodies.count == 2
        }
        let first = try AccountStateFixture.messageID(ipad, body: "first")
        let second = try AccountStateFixture.messageID(ipad, body: "second")
        // Accept's held delivery receipt: on the phone Carol's message becomes delivered.
        let delivered: Holds = { $0.incomingStatuses.contains("\(LinkedAccount.bobTimestamp + 5):delivered") }
        try await state("delivered state", { try await requests.accept(conversationID: carolChat) }, holds: delivered)
        try await state("read state") {
            try await ReadReceiptCoordinator(messages: ipad.messages, sender: ipad.sender)
                .conversationViewed(conversationID: account.peerChat)
        } holds: {
            $0.incomingStatuses.contains("\(LinkedAccount.bobTimestamp):read") && $0.unread == 0
        }
        try await state("reaction") {
            try await ipad.sender.sendReaction(
                conversationID: account.peerChat, messageID: account.peerIncoming, emoji: "👍", remove: false
            )
        } holds: {
            $0.ownReactions == ["\(LinkedAccount.bobTimestamp):👍"]
        }
        try await state("edit") {
            try await ipad.sender.sendEdit(conversationID: account.peerChat, messageID: first, body: "first, edited")
        } holds: {
            $0.outgoingBodies.contains { $0.hasSuffix(":first, edited") }
        }
        try await state("pin") {
            try await ipad.sender.sendPin(conversationID: account.peerChat, messageID: first, unpin: false)
        } holds: {
            $0.pinned == 1
        }
        try await state("timer stop") {
            try await ipad.sender.sendTimerUpdate(conversationID: account.peerChat, seconds: 0)
        } holds: {
            $0.timer == nil
        }
        // An explicit stop is a RECORDED Off (a version row the phone's later older changes lose to), unlike an expiry.
        let timerVersion = try AccountStateFixture.query(phone) { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT timestamp FROM account_state_versions WHERE key = ?",
                arguments: [AccountStateVersions.timerKey(conversationID: account.phoneChat)]
            )
        }
        XCTAssertNotNil(timerVersion, "the timer stop recorded no version on the phone")
        try await state("account-scoped message deletion") {
            try ipad.messages.deleteForMe(messageID: second)
            await publisher.publishPending()
        } holds: {
            !$0.outgoingBodies.contains { $0.hasSuffix(":second") }
        }
        try await state("folder") {
            let work = try ipad.conversations.createFolder(name: "Work")
            try ipad.conversations.assign(conversationID: account.peerChat, toFolder: work.id)
            await publisher.publishPending()
        } holds: {
            $0.folders.contains { $0.contains(":Work:0:\(bob)") }
        }
        try await state("privacy toggles") {
            var changed = try preferences.read()
            changed.readReceipts = false
            changed.linkPreviews = false
            changed.defaultTimerSeconds = 86400
            try preferences.write(changed)
            await publisher.publishPending()
        } holds: {
            $0.privacy == [false, true, false] && $0.defaultTimer == 86400
        }
        try await state("nickname") {
            try PeerProfileStore(database: ipad.database).setNickname(
                conversationID: account.peerChat, nickname: XCTUnwrap(ContactNickname("Mars")), now: 1_767_225_600_000
            )
            await publisher.publishPending()
        } holds: {
            $0.nicknames.map(\.nickname) == ["Mars"]
        }
        try await state("block") {
            try await requests.block(conversationID: account.peerChat)
        } holds: {
            $0.blocked
        }
        neverListedDevices(account)
        XCTAssertEqual(
            try AccountStateFixture.probe(ipad, bob: bob).folders,
            try AccountStateFixture.probe(phone, bob: bob).folders,
            "the devices did not converge"
        )
    }

    func testAQueuedFolderIsKeptWhileThePhoneIsUnreachableAndSentOnTheNextRun() async throws {
        let account = try await AccountStateFixture.account(
            in: XCTUnwrap(directory),
            peerOwnPuts: [RouteResponse(status: 500), ProtocolFixture.accepted]
        )
        let ipad = account.peer
        let publisher = AccountStatePublisher(sender: ipad.sender, store: AccountStateStore(database: ipad.database))
        await publisher.publishPending()
        _ = try ipad.conversations.createFolder(name: "Later")

        let refused = await publisher.publishPending()

        XCTAssertEqual(refused, 0)
        let queued = try AccountStateFixture.query(ipad) { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM account_state_outbox") ?? 0
        }
        XCTAssertEqual(queued, 1, "a refused send dropped the queued folder")

        let sent = try await ipadEmits(account) {
            let completed = await publisher.publishPending()
            XCTAssertEqual(completed, 1)
        }
        try await phoneApplies(sent, account, "folder after the retry")
        XCTAssertEqual(try AccountStateFixture.probe(account.phone, bob: account.bob.aci).folders.count, 1)
        let left = try AccountStateFixture.query(ipad) { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM account_state_outbox") ?? 0
        }
        XCTAssertEqual(left, 0, "the row stayed after the 2xx")
    }

    func testAMessageExpiringOnTheIPadIsNeverAnEvent() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let ipad = account.peer
        let publisher = AccountStatePublisher(sender: ipad.sender, store: AccountStateStore(database: ipad.database))
        await publisher.publishPending()
        try await ipad.sender.sendTimerUpdate(conversationID: account.peerChat, seconds: 3600)
        try await ipad.sender.sendText(conversationID: account.peerChat, body: "short lived")
        let before = try ipad.batches(to: account.phone.aci).count

        let removed = try ipad.messages.deleteExpired(now: Date().addingTimeInterval(3 * 86400))
        await publisher.publishPending()

        XCTAssertFalse(removed.isEmpty, "nothing expired: the test pins nothing")
        XCTAssertEqual(try ipad.batches(to: account.phone.aci).count, before, "an expiry produced a sync")
        let outbox = try AccountStateFixture.query(ipad) { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM account_state_outbox") ?? 0
        }
        XCTAssertEqual(outbox, 0, "an expiry queued a publication")
    }
}
