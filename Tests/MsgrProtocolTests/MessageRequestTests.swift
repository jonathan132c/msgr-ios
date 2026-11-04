import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS AC4 / AC5 / AC6: a stranger's first envelope is a pending message request (counted, not listed, no
/// receipt or typing indicator sent while it is viewed; Accept sends the held delivery receipt); Block / Unblock go
/// through `/accounts/blocks/{aci}` and a blocked aci's envelopes are acked without a row; the launch reconcile keeps
/// the server's list; Report deletes locally and sends nothing but the block.
final class MessageRequestTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice, a stranger to Bob, has sent him one text he processed: his chat with her is a pending request.
    private struct Request {
        let alice: MessagingParty
        let bob: MessagingParty
        let aliceConversation: String
        let bobConversation: String
        let first: EnvelopeOutcome
        let actions: ConversationRequestActions
    }

    private func request() async throws -> Request {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let aliceConversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try await alice.sender.sendText(conversationID: aliceConversation, body: "hello, stranger")
        let first = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        let bobConversation = try XCTUnwrap(bob.conversations.pendingRequests().first?.id)
        return Request(
            alice: alice,
            bob: bob,
            aliceConversation: aliceConversation,
            bobConversation: bobConversation,
            first: first,
            actions: ConversationRequestActions(
                client: bob.server.client,
                messages: bob.messages,
                conversations: bob.conversations,
                sender: bob.sender
            )
        )
    }

    private func blocksRoute(_ method: String, _ aci: String) -> String {
        "\(method) /v1/accounts/blocks/\(aci)"
    }

    // MARK: - AC4

    func testAStrangersFirstEnvelopeIsAPendingRequestCountedNotListedAndSilent() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)

        guard case let .storedText(_, receipt) = request.first else { return XCTFail("unexpected \(request.first)") }
        XCTAssertEqual(receipt, .held)
        XCTAssertEqual(try bob.messages.access(conversationID: request.bobConversation).requestState, .pending)
        let list = try bob.conversations.snapshot(ChatListQuery())
        XCTAssertFalse(list.entries.contains { $0.id == request.bobConversation }, "a request is never listed")
        XCTAssertEqual(list.requestCount, 1)

        // Viewing it and typing in it submit nothing.
        let viewed = try await ReadReceiptCoordinator(messages: bob.messages, sender: bob.sender)
            .conversationViewed(conversationID: request.bobConversation)
        let typed = try await bob.sender.sendTyping(.started, conversationID: request.bobConversation)

        XCTAssertEqual(viewed, 0)
        XCTAssertFalse(typed)
        XCTAssertTrue(bob.server.requests(bob.putMessages(to: alice.aci)).isEmpty, "a receipt or typing left")
        XCTAssertEqual(try bob.messages.unreadIncoming(conversationID: request.bobConversation).count, 1)
    }

    /// A timer change is a message to the peer: refused for a pending request (and a blocked chat), nothing written or
    /// submitted.
    func testATimerChangeIsRefusedForAPendingRequestAndABlockedChat() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)
        let rowsBefore = try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages")

        do throws(MessageSendFailure) {
            try await bob.sender.sendTimerUpdate(conversationID: request.bobConversation, seconds: 30)
            XCTFail("a timer change reached a pending request")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }

        bob.server.on(blocksRoute("PUT", alice.aci), ProtocolFixture.accepted)
        try await request.actions.block(conversationID: request.bobConversation)
        try bob.conversations.acceptRequest(conversationID: request.bobConversation)
        do throws(MessageSendFailure) {
            try await bob.sender.sendTimerUpdate(conversationID: request.bobConversation, seconds: 30)
            XCTFail("a timer change reached a blocked chat")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }

        XCTAssertNil(try bob.messages.snapshot(conversationID: request.bobConversation).timerSeconds)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), rowsBefore)
        XCTAssertTrue(bob.server.requests(bob.putMessages(to: alice.aci)).isEmpty, "a timer update left")
    }

    func testAcceptListsTheChatAndSendsTheHeldDeliveryReceiptOnce() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)

        let sent = try await request.actions.accept(conversationID: request.bobConversation)

        XCTAssertEqual(sent, 1)
        let list = try bob.conversations.snapshot(ChatListQuery())
        XCTAssertTrue(list.entries.contains { $0.id == request.bobConversation })
        XCTAssertEqual(list.requestCount, 0)
        let receipts = try bob.batches(to: alice.aci)
        XCTAssertEqual(receipts.count, 1)
        let applied = try await alice.processor.process(MessagingFixture.envelope(receipts[0], from: bob))
        XCTAssertEqual(applied, .applied(.receiptApplied(updated: 1)), "the held receipt names Alice's message")

        let again = try await bob.sender.sendHeldDeliveryReceipts(conversationID: request.bobConversation)
        XCTAssertEqual(again, 0, "a receipt is sent once")
    }

    // MARK: - AC5

    func testBlockPutsTheAciAndALaterEnvelopeIsAckedWithoutARow() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)
        bob.server.on(blocksRoute("PUT", alice.aci), ProtocolFixture.accepted)

        try await request.actions.block(conversationID: request.bobConversation)

        XCTAssertEqual(bob.server.requests(blocksRoute("PUT", alice.aci)).count, 1)
        XCTAssertTrue(try bob.messages.isBlocked(aci: alice.aci))
        XCTAssertEqual(try bob.conversations.snapshot(ChatListQuery()).requestCount, 0, "a blocked request is hidden")
        let rowsBefore = try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages")

        try await alice.sender.sendText(conversationID: request.aliceConversation, body: "still there?")
        let envelope = try MessagingFixture.lastEnvelope(from: alice, to: bob)
        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .droppedFromBlocked)
        XCTAssertTrue(try bob.messages.isProcessed(guid: envelope.guid), "recorded, so it is acked")
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), rowsBefore)
        XCTAssertTrue(bob.server.requests(bob.putMessages(to: alice.aci)).isEmpty, "no receipt to a blocked aci")
        let replay = try await bob.processor.process(envelope)
        XCTAssertEqual(replay, .duplicate)
    }

    func testAFailedBlockChangesNothingLocally() async throws {
        let request = try await request()
        request.bob.server.on(blocksRoute("PUT", request.alice.aci), RouteResponse(status: 500))

        do {
            try await request.actions.block(conversationID: request.bobConversation)
            XCTFail("a refused block succeeded")
        } catch {
            XCTAssertEqual(error, .network)
        }
        XCTAssertFalse(try request.bob.messages.isBlocked(aci: request.alice.aci))
    }

    func testTheLaunchReconcileKeepsTheServersBlocksAndDropsOthers() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)
        let stranger = UUID().uuidString.lowercased()
        bob.server.on(
            "GET /v1/accounts/blocks",
            RouteResponse.json(200, #"{"blocks":["\#(alice.aci)","\#(stranger)"]}"#),
            RouteResponse.json(200, #"{"blocks":[]}"#)
        )

        try await request.actions.reconcileBlocks()

        XCTAssertTrue(try bob.messages.isBlocked(aci: alice.aci), "the server's block is kept")
        XCTAssertTrue(try bob.messages.isBlocked(aci: stranger), "a block from another device applies here")
        XCTAssertEqual(try bob.conversations.snapshot(ChatListQuery()).entries.count, 0, "nothing new is listed")

        try await request.actions.reconcileBlocks()

        XCTAssertFalse(try bob.messages.isBlocked(aci: alice.aci), "the server wins: unblocked elsewhere")
        XCTAssertFalse(try bob.messages.isBlocked(aci: stranger))
    }

    func testUnblockDeletesTheAciAndTheNextEnvelopeIsProcessed() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)
        bob.server.on(blocksRoute("PUT", alice.aci), ProtocolFixture.accepted)
        bob.server.on(blocksRoute("DELETE", alice.aci), ProtocolFixture.accepted)
        try await request.actions.block(conversationID: request.bobConversation)

        try await request.actions.unblock(conversationID: request.bobConversation)

        XCTAssertEqual(bob.server.requests(blocksRoute("DELETE", alice.aci)).count, 1)
        XCTAssertFalse(try bob.messages.isBlocked(aci: alice.aci))
        try await alice.sender.sendText(conversationID: request.aliceConversation, body: "back again")
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedText(id, _) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertEqual(try MessagingFixture.column(bob.database, "body", messageID: id) as String?, "back again")
    }

    // MARK: - AC6

    func testReportBlocksDeletesTheMessagesRecordsAReportAndSendsOnlyTheBlock() async throws {
        let request = try await request()
        let (alice, bob) = (request.alice, request.bob)
        bob.server.on(blocksRoute("PUT", alice.aci), ProtocolFixture.accepted)
        let before = bob.server.requests.count

        try await request.actions.report(conversationID: request.bobConversation)

        // MSGR-7.5-IOS: after the block's 2xx its own-device `blockSync` reads this account's device list ONCE
        // (`GET /devices`, no other device here, so no sync batch); nothing else, and nothing about the wiped messages,
        // leaves. MSGR-11.73-IOS: the exact request list, so a second devices read fails too.
        let sent = bob.server.requests.dropFirst(before).map(RouteStubURLProtocol.route(of:))
        XCTAssertEqual(
            sent,
            [blocksRoute("PUT", alice.aci), "GET /v1/devices"],
            "nothing but the block and its one device-list read left the device"
        )
        XCTAssertTrue(try bob.messages.isBlocked(aci: alice.aci))
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages WHERE conversation_id = ?", [
                request.bobConversation,
            ]),
            0
        )
        XCTAssertEqual(try bob.conversations.reportCount(aci: alice.aci), 1)
    }
}
