import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Real Signal ciphertext and the actual StoreContext transaction; refusals are acknowledged guid-only.
final class StoryEnvelopeTests: XCTestCase {
    func testBlockedPendingAbsentAndNonmemberEnvelopesAreAcknowledgedGuidOnly() async throws {
        for mode in ["blocked", "pending", "absent", "unknown-group", "nonmember", "pending-member", "left"] {
            let root = try ProtocolFixture.tempDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let pair = try await DeliveryFixture.pair(in: root)
            let groupStory = try XCTUnwrap(ContentDocument.Story(
                timestamp: StoryFixture.now, text: .init(body: "group", background: "#3E6B14", font: "body"),
                groupId: StoryFixture.group
            ))
            if ["nonmember", "pending-member", "left"].contains(mode) {
                _ = try GroupStore(database: pair.bob.database).save(GroupRecord(
                    id: StoryFixture.group, key: nil, revision: 1, name: "Tenants Union",
                    membership: mode == "left" ? .left : .member,
                    members: mode == "nonmember" ? [] : [GroupMember(
                        aci: pair.alice.aci, role: mode == "pending-member" ? .pending : .member
                    )]
                ))
            }
            try await pair.bob.database.queue.write { db in
                if mode == "blocked" {
                    try db.execute(sql: "UPDATE conversations SET blocked = 1")
                }
                if mode == "pending" {
                    try db.execute(sql: "UPDATE conversations SET request_state = 'pending'")
                }
                if mode == "absent" {
                    try db.execute(sql: "DELETE FROM conversations")
                }
            }
            let count = try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM conversations")
            let document = ["blocked", "pending", "absent"].contains(mode)
                ? try StoryFixture.text() : .story(groupStory)
            let envelope = try await StoryFixture.envelope(document.encoded(), pair: pair)
            let coordinator = DeliveryCoordinator(
                processor: StoryFixture.processor(pair.bob), messages: pair.bob.messages, client: pair.bob.server.client
            )
            let decision = await coordinator.handle(envelope)
            XCTAssertEqual(decision, .ack, mode)
            XCTAssertTrue(try pair.bob.messages.isProcessed(guid: envelope.guid), mode)
            XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM stories"), 0, mode)
            XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM messages"), 0, mode)
            XCTAssertEqual(
                try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM conversations"), count, mode
            )
        }
    }

    func testBothSharedValidVectorsPersistEveryFieldAndInvalidVectorsCreateNoSystemRows() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let processor = StoryFixture.processor(pair.bob)
        _ = try GroupStore(database: pair.bob.database).save(GroupRecord(
            id: StoryFixture.group, key: nil, revision: 1, name: "Tenants Union",
            members: [GroupMember(aci: pair.alice.aci, role: .member)]
        ))
        for vector in try StoryFixture.vectors() {
            // The shared text/photo vectors intentionally have the same timestamp. Clear only between valid proofs.
            try await pair.bob.database.queue.write { try $0.execute(sql: "DELETE FROM stories") }
            let envelope = try await StoryFixture.envelope(vector.data, pair: pair)
            let outcome = try await processor.process(envelope)
            XCTAssertTrue(try pair.bob.messages.isProcessed(guid: envelope.guid))
            if vector.valid {
                XCTAssertEqual(outcome, .story(nil))
                let row = try XCTUnwrap(StoryStore(database: pair.bob.database).records().first)
                XCTAssertEqual(row.authorAci, pair.alice.aci)
                XCTAssertEqual(row.content.timestamp, StoryFixture.now)
                XCTAssertEqual(row.receivedAt, StoryFixture.now)
                XCTAssertEqual(row.expiresAt, StoryFixture.now + 86_400_000)
                XCTAssertFalse(row.viewed)
                if vector.id == "story-text" {
                    XCTAssertEqual(row.content.body, "Rally at noon")
                    XCTAssertEqual(row.content.background, "#3E6B14")
                    XCTAssertEqual(row.content.font, "display")
                    XCTAssertEqual(row.content.caption, "See you there")
                    XCTAssertEqual(row.content.linkURL, "https://example.org/rally")
                    XCTAssertNil(row.content.attachmentJSON)
                } else {
                    XCTAssertEqual(row.content.groupId, StoryFixture.group)
                    XCTAssertEqual(row.content.caption, "Tonight")
                    XCTAssertNil(row.content.body)
                    XCTAssertTrue(row.content.attachmentJSON?.contains("5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c") == true)
                    XCTAssertFalse(row.content.attachmentJSON?.contains("local_file") == true)
                }
            } else {
                XCTAssertEqual(outcome, .story(.malformed))
                XCTAssertTrue(try StoryStore(database: pair.bob.database).records().isEmpty)
            }
        }
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM messages"), 0)
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM attachments"), 0)
    }

    func testStoryAndGuidInsertionFailuresRollBackProtocolStateAndAllowRedelivery() async throws {
        for table in ["stories", "processed_envelopes", "sessions"] {
            let root = try ProtocolFixture.tempDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let pair = try await DeliveryFixture.pair(in: root)
            let processor = StoryFixture.processor(pair.bob)
            let envelope = try await StoryFixture.envelope(StoryFixture.text().encoded(), pair: pair)
            XCTAssertNotNil(try? PreKeySignalMessage(bytes: envelope.content))
            try await pair.bob.database.queue.write { db in
                try db.execute(sql: """
                CREATE TEMP TRIGGER fail_story BEFORE INSERT ON \(table)
                BEGIN SELECT RAISE(ABORT, 'injected'); END
                """)
            }
            let coordinator = DeliveryCoordinator(
                processor: processor,
                messages: pair.bob.messages,
                client: pair.bob.server.client
            )
            let failed = await coordinator.handle(envelope)
            XCTAssertEqual(failed, .retryLater, table)
            XCTAssertFalse(try pair.bob.messages.isProcessed(guid: envelope.guid), table)
            XCTAssertTrue(try StoryStore(database: pair.bob.database).records().isEmpty)
            XCTAssertEqual(try pair.bob.party.store.activeSessionDeviceIds(for: pair.alice.aci), [])
            try await pair.bob.database.queue.write { try $0.execute(sql: "DROP TRIGGER fail_story") }
            let retried = await coordinator.handle(envelope)
            XCTAssertEqual(retried, .ack, table)
            XCTAssertEqual(try StoryStore(database: pair.bob.database).records().count, 1)
            // A replay with unreadable bytes proves the duplicate check precedes decryption.
            let replay = IncomingEnvelope(
                guid: envelope.guid,
                type: "story",
                sourceAci: pair.alice.aci,
                sourceDeviceId: 1,
                timestamp: StoryFixture.now,
                content: Data()
            )
            let duplicate = try await processor.process(replay)
            XCTAssertEqual(duplicate, .duplicate)
        }
    }

    func testEstablishedSignalMessageReceiptAndAuthorTimestampDeduplication() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let setup = try await DeliveryFixture.envelopes(pair, ["establish"])
        _ = try await pair.bob.processor.process(XCTUnwrap(setup.first))
        _ = try await pair.alice.processor.process(MessagingFixture.lastEnvelope(from: pair.bob, to: pair.alice))
        let processor = StoryFixture.processor(pair.bob)
        for index in 0 ..< 2 {
            let envelope = try await StoryFixture.envelope(StoryFixture.text().encoded(), pair: pair)
            XCTAssertNil(try? PreKeySignalMessage(bytes: envelope.content))
            XCTAssertNotNil(try? SignalMessage(bytes: envelope.content))
            let result = try await processor.process(envelope)
            XCTAssertEqual(result, index == 0 ? .story(nil) : .story(.duplicate))
        }
        XCTAssertEqual(try StoryStore(database: pair.bob.database).records().count, 1)
    }

    /// A refused story still learns the sender's new identity key the way every envelope does: the trust becomes
    /// changedUnverified and the existing conversation gets its one safety-number notice (the playbook's "a changed
    /// identity key ALWAYS inserts an identityChanged notice"); only the story itself is dropped.
    func testRefusedStoryIdentityChangeKeepsUnverifiedTrustAndTheSafetyNumberNotice() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let address = try ProtocolAddress(name: pair.alice.aci, deviceId: 1)
        _ = try pair.bob.party.store.saveIdentity(
            IdentityKeyPair.generate().identityKey,
            for: address,
            context: NullContext()
        )
        try await pair.bob.database.queue
            .write { try $0.execute(sql: "UPDATE conversations SET request_state = 'pending'") }
        let envelope = try await StoryFixture.envelope(StoryFixture.text().encoded(), pair: pair)
        let result = try await StoryFixture.processor(pair.bob).process(envelope)
        XCTAssertEqual(result, .story(.unauthorized))
        XCTAssertEqual(try pair.bob.party.store.identityTrust(for: address), .changedUnverified)
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM stories"), 0)
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM messages"), 1)
        XCTAssertEqual(try ProtocolFixture.rows(
            pair.bob.database, "SELECT COUNT(*) FROM messages WHERE system_type = 'identityChanged'"
        ), 1)
    }
}
