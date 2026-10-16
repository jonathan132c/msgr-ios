import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

final class GroupEnvelopeAtomicityTests: XCTestCase {
    func testFailedGroupMessageSaveRollsBackSenderKeyAndRetriesExactlyOnce() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try await GroupScenario.make(in: root)
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        try await group.alice.party.sender.sendGroupText(
            conversationID: conversation, body: "group message survives", groups: group.alice.groups
        )
        for envelope in try group.oneToOneEnvelopes(to: group.bob) {
            _ = try await group.bob.party.processor.process(envelope)
        }
        let database = group.bob.party.database
        let before = try await database.queue
            .read { db in try Data.fetchAll(db, sql: "SELECT record FROM sender_keys") }
        XCTAssertFalse(before.isEmpty)
        try await database.queue.write { db in
            try db.execute(sql: """
            CREATE TEMP TRIGGER reject_group_save BEFORE INSERT ON messages
            WHEN NEW.direction = 'incoming' AND NEW.kind = 'text'
            BEGIN SELECT RAISE(ABORT, 'injected message save failure'); END
            """)
        }
        let envelope = try group.groupEnvelope(group.lastBatch(), to: group.bob)
        do {
            _ = try await group.bob.party.processor.process(envelope)
            XCTFail("a failed group message save passed")
        } catch {
            XCTAssertEqual(error, .storage)
        }
        let after = try await database.queue.read { db in try Data.fetchAll(db, sql: "SELECT record FROM sender_keys") }
        XCTAssertEqual(after, before, "the failed save consumed the sender-key ratchet")
        XCTAssertFalse(try group.bob.party.messages.isProcessed(guid: envelope.guid))
        try await database.queue.write { db in try db.execute(sql: "DROP TRIGGER reject_group_save") }
        guard case let .storedText(messageID, _) = try await group.bob.party.processor.process(envelope) else {
            return XCTFail("redelivery did not decrypt")
        }
        XCTAssertEqual(
            try MessagingFixture.column(database, "body", messageID: messageID) as String?,
            "group message survives"
        )
        let duplicate = try await group.bob.party.processor.process(envelope)
        XCTAssertEqual(duplicate, .duplicate)
    }
}
