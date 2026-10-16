import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// A transient message write must not consume the ciphertext's ratchet state.
final class EnvelopeAtomicityTests: XCTestCase {
    func testFirstMessageSurvivesAnApplyFailureAndRedeliveryBeforeSecondMessage() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let envelopes = try await DeliveryFixture.envelopes(pair, ["first must survive", "second must survive"])
        let first = try XCTUnwrap(envelopes.first)
        let second = try XCTUnwrap(envelopes.last)
        let coordinator = try DeliveryFixture.coordinator(pair.bob)
        try await pair.bob.database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER reject_incoming_text BEFORE INSERT ON messages
            WHEN NEW.direction = 'incoming' AND NEW.kind = 'text'
            BEGIN SELECT RAISE(ABORT, 'injected transient write failure'); END
            """)
        }

        let failed = await coordinator.handle(first)
        XCTAssertEqual(failed, .retryLater, "a failed save must never be acknowledged")
        XCTAssertFalse(try pair.bob.messages.isProcessed(guid: first.guid))
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(
            try pair.bob.party.store.activeSessionDeviceIds(for: pair.alice.aci), [],
            "the failed save must roll back the newly received session too"
        )
        try await pair.bob.database.queue.write { db in
            try db.execute(sql: "DROP TRIGGER reject_incoming_text")
        }

        let retried = await coordinator.handle(first)
        let next = await coordinator.handle(second)
        let duplicate = await coordinator.handle(first)
        XCTAssertEqual(retried, .ack)
        XCTAssertEqual(next, .ack)
        XCTAssertEqual(duplicate, .ack)
        let conversation = try pair.bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        let messages = try pair.bob.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(messages.compactMap(\.body), ["first must survive", "second must survive"])
        XCTAssertEqual(messages.count, 2, "no undecryptable placeholder or duplicate may replace a saved text")
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT count(*) FROM processed_envelopes"), 2)
    }

    func testCiphertextSaveFailureCanBeRecoveredAfterReopeningDatabase() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let setup = try await DeliveryFixture.envelopes(pair, ["establish session"])
        _ = try await pair.bob.processor.process(XCTUnwrap(setup.first))
        // Deliver Bob's actual encrypted receipt so Alice starts sending ordinary ciphertext.
        _ = try await pair.alice.processor.process(MessagingFixture.lastEnvelope(from: pair.bob, to: pair.alice))
        let envelopes = try await DeliveryFixture.envelopes(pair, ["first ciphertext", "second ciphertext"])
        let first = try XCTUnwrap(envelopes.first)
        XCTAssertEqual(first.type, "ciphertext")
        let peer = try ProtocolAddress(name: pair.alice.aci, deviceId: 1)
        let before = try XCTUnwrap(pair.bob.party.store.loadSession(for: peer, context: NullContext())).serialize()
        try await pair.bob.database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER reject_ciphertext_save BEFORE INSERT ON messages
            WHEN NEW.direction = 'incoming' AND NEW.kind = 'text'
            BEGIN SELECT RAISE(ABORT, 'injected transient write failure'); END
            """)
        }
        let coordinator = try DeliveryFixture.coordinator(pair.bob)
        let decision = await coordinator.handle(first)
        XCTAssertEqual(decision, .retryLater)
        XCTAssertFalse(try pair.bob.messages.isProcessed(guid: first.guid))
        XCTAssertEqual(
            try pair.bob.party.store.loadSession(for: peer, context: NullContext())?.serialize(), before,
            "an existing receive ratchet must roll back byte for byte"
        )

        // A real close/reopen drops the temporary failure trigger and proves retry uses durable state.
        try pair.bob.database.close()
        let reopened = try pair.bob.party.reopened()
        let messages = MessageStore(database: reopened.database)
        let processor = EnvelopeProcessor(
            store: reopened.store,
            messages: messages,
            sender: MessageSender(store: reopened.store, messages: messages, client: pair.bob.server.client),
            localAci: pair.bob.aci,
            localDeviceId: pair.bob.deviceId
        )
        let retry = try await processor.process(first)
        guard case .storedText = retry else { return XCTFail("first ciphertext was lost: \(retry)") }
        _ = try await processor.process(XCTUnwrap(envelopes.last))
        let duplicate = try await processor.process(first)
        XCTAssertEqual(duplicate, .duplicate)
        let conversation = try ConversationStore(database: reopened.database)
            .openOrCreateDirectConversation(aci: pair.alice.aci)
        let snapshot = try messages.snapshot(conversationID: conversation)
        XCTAssertEqual(
            snapshot.messages.compactMap(\.body),
            ["establish session", "first ciphertext", "second ciphertext"]
        )
        XCTAssertEqual(snapshot.messages.count, 3)
    }

    func testAProtocolStoreCallbackWriteFailureIsRetryableAndPreservesTheFirstMessage() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let sent = try await DeliveryFixture.envelopes(pair, ["retry after callback failure"])
        let envelope = try XCTUnwrap(sent.first)
        try await pair.bob.database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER reject_session_write BEFORE INSERT ON sessions
            BEGIN SELECT RAISE(ABORT, 'injected protocol store write failure'); END
            """)
        }
        let coordinator = try DeliveryFixture.coordinator(pair.bob)
        let rejected = await coordinator.handle(envelope)
        XCTAssertEqual(rejected, .retryLater, "a native store callback failure is never poison that may be ACKed")
        XCTAssertFalse(try pair.bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(try pair.bob.party.store.activeSessionDeviceIds(for: pair.alice.aci), [])
        try await pair.bob.database.queue.write { db in try db.execute(sql: "DROP TRIGGER reject_session_write") }
        let retried = await coordinator.handle(envelope)
        XCTAssertEqual(retried, .ack)
        let conversation = try pair.bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        XCTAssertEqual(
            try pair.bob.messages.snapshot(conversationID: conversation).messages.compactMap(\.body),
            ["retry after callback failure"]
        )
    }

    func testProtocolContextExpiresAndCannotWriteAnotherDatabase() throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try ProtocolFixture.party(name: "first", in: root)
        let second = try ProtocolFixture.party(name: "second", in: root)
        let messages = MessageStore(database: second.database)
        var escaped: StoreContext?
        try first.store.withTransaction { context in
            escaped = context
            XCTAssertThrowsError(try messages.isProcessed(guid: "foreign", context: context))
        }
        struct ForeignContext: StoreContext {}
        XCTAssertThrowsError(try first.store.loadSession(
            for: ProtocolAddress(name: UUID().uuidString.lowercased(), deviceId: 1), context: ForeignContext()
        ))
        let expired = try XCTUnwrap(escaped)
        XCTAssertThrowsError(try first.store.loadSession(
            for: ProtocolAddress(name: UUID().uuidString.lowercased(), deviceId: 1), context: expired
        ))
        XCTAssertEqual(try ProtocolFixture.rows(second.database, "SELECT count(*) FROM processed_envelopes"), 0)
    }
}
