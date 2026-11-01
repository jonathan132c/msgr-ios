import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC1, offline catch-up: the phone changes account state while the linked peer is offline; the peer then
/// catches up through its production DeliveryCoordinator drain (`GET /messages`, two pages, a redelivered duplicate in
/// the queue, every envelope acked only after its transaction) and ends with exactly the phone's state — and a second
/// full redelivery (a crash before the acks) changes nothing.
final class AccountStateSyncOfflineTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnOfflinePeerCatchesUpThroughTheDrainAndConvergesExactlyOnce() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let before = try AccountStateFixture.probe(account.peer, bob: account.bob.aci)

        let queued = try await AccountStateFixture.phoneEmits(account) {
            try await phone.sender.sendText(conversationID: account.phoneChat, body: "while you were away")
            try await phone.sender.sendReaction(
                conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "👍", remove: false
            )
            try await phone.sender.sendReaction(
                conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "🎉", remove: false
            )
            let sent = try AccountStateFixture.messageID(phone, body: "while you were away")
            try await phone.sender.sendPin(conversationID: account.phoneChat, messageID: sent, unpin: false)
            try await phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 3600)
            let folder = try phone.conversations.createFolder(name: "Later")
            try phone.conversations.assign(conversationID: account.phoneChat, toFolder: folder.id)
            await publisher.publishPending()
            try await ReadReceiptCoordinator(messages: phone.messages, sender: phone.sender)
                .conversationViewed(conversationID: account.phoneChat)
        }
        XCTAssertEqual(queued.count, 7)
        let peer = account.peer
        // The relay redelivers the first envelope (same guid) at the end of the second page.
        let firstPage = Array(queued.prefix(4))
        let secondPage = Array(queued.dropFirst(4)) + [queued[0]]
        try peer.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page(firstPage, more: true),
            DeliveryFixture.page(secondPage, more: false),
            DeliveryFixture.page(queued, more: false)
        )
        for envelope in queued {
            peer.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let coordinator = try DeliveryFixture.coordinator(peer)

        _ = try await coordinator.drain()

        let caughtUp = try AccountStateFixture.probe(peer, bob: account.bob.aci)
        XCTAssertNotEqual(caughtUp, before)
        let phoneState = try AccountStateFixture.probe(phone, bob: account.bob.aci)
        XCTAssertEqual(caughtUp, phoneState, "the peer did not converge")
        XCTAssertEqual(caughtUp.ownReactions, ["\(LinkedAccount.bobTimestamp):🎉"])
        XCTAssertEqual(Set(DeliveryFixture.deletedGuids(peer)), Set(queued.map(\.guid)), "every envelope was acked")
        let rows = try AccountStateFixture.stateRows(peer)

        // A crash before the acks: the whole queue again.
        _ = try await coordinator.drain()

        XCTAssertEqual(try AccountStateFixture.probe(peer, bob: account.bob.aci), caughtUp)
        XCTAssertEqual(try AccountStateFixture.stateRows(peer), rows, "a redelivered change applied twice")
    }
}
