import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

final class StoryDeliveryTests: XCTestCase {
    func testDisabledReceiptAndReplayReportOnlyReasonsAfterGuidCommit() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let envelope = try await StoryFixture.envelope(StoryFixture.text().encoded(), pair: pair)
        var off = PrivacyPreferences.defaults
        off.stories = false
        try PreferencesStore(database: pair.bob.database).write(off)
        let reasons = Locked<[StoryDiscardReason]>([])
        let committed = Locked<[Bool]>([])
        let messages = pair.bob.messages
        let guid = envelope.guid
        let processor = StoryFixture.processor(pair.bob) { reason in
            reasons.mutate { $0.append(reason) }
            committed.mutate { $0.append((try? messages.isProcessed(guid: guid)) == true) }
        }
        let first = try await processor.process(envelope)
        let replay = try await processor.process(envelope)
        XCTAssertEqual(first, .story(.disabled))
        XCTAssertEqual(replay, .duplicate)
        XCTAssertEqual(reasons.value, [.disabled, .duplicate])
        XCTAssertEqual(committed.value, [true, true])
        XCTAssertTrue(try StoryStore(database: pair.bob.database).records().isEmpty)
    }

    func testMailboxAcknowledgmentObservesCommittedStoryAndGuid() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let envelope = try await StoryFixture.envelope(StoryFixture.text().encoded(), pair: pair)
        try pair.bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([envelope], more: false))
        let route = DeliveryFixture.delete(envelope.guid)
        pair.bob.server.on(route, ProtocolFixture.accepted)
        let acknowledged = expectation(description: "relay received story acknowledgment after commit")
        pair.bob.server.hold(route) { acknowledged.fulfill() }
        defer { pair.bob.server.release(route) }
        let coordinator = DeliveryCoordinator(
            processor: StoryFixture.processor(pair.bob), messages: pair.bob.messages, client: pair.bob.server.client
        )
        let draining = Task { try await coordinator.drain() }
        await fulfillment(of: [acknowledged], timeout: 5)
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try StoryStore(database: pair.bob.database).records().count, 1)
        pair.bob.server.release(route)
        let result = try await draining.value
        XCTAssertTrue(result.completed)
        XCTAssertTrue(result.newTexts.isEmpty)
        XCTAssertEqual(DeliveryFixture.deletedGuids(pair.bob), [envelope.guid])
    }

    func testStoryReceiptNeverDownloadsAttachment() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        _ = try GroupStore(database: pair.bob.database).save(GroupRecord(
            id: StoryFixture.group, key: nil, revision: 1, name: "Tenants Union",
            members: [GroupMember(aci: pair.alice.aci, role: .member)]
        ))
        let transport = RefusingStoryObjectTransport()
        let sender = MessageSender(
            store: pair.bob.party.store,
            messages: pair.bob.messages,
            client: pair.bob.server.client,
            transport: transport
        )
        let processor = EnvelopeProcessor(
            store: pair.bob.party.store, messages: pair.bob.messages, sender: sender,
            localAci: pair.bob.aci, localDeviceId: 1,
            clock: PreKeyClock { Date(timeIntervalSince1970: Double(StoryFixture.now) / 1000) }
        )
        let downloads = Locked(0)
        let downloader = AttachmentDownloader(
            messages: pair.bob.messages, client: pair.bob.server.client, transport: transport,
            store: AttachmentFixture.store(for: pair.bob, root: root)
        )
        let coordinator = DeliveryCoordinator(
            processor: processor, messages: pair.bob.messages, client: pair.bob.server.client,
            onAttachmentAcked: {
                downloads.mutate { $0 += 1 }
                _ = await downloader.downloadPending()
            }
        )
        let bytes = try StoryFixture.vector("story-photo-group")
        let envelope = try await StoryFixture.envelope(bytes, pair: pair)
        let result = await coordinator.handle(envelope)
        XCTAssertEqual(result, .ack)
        XCTAssertEqual(downloads.value, 0)
        XCTAssertEqual(transport.calls.value, 0)
        XCTAssertFalse(pair.bob.server.requests.contains { $0.url?.path.contains("attachments") == true })
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM attachments"), 0)
    }

    func testCorruptSignalCiphertextIsAcknowledgedGuidOnlyAndReportedAfterCommit() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        let diagnostics = Locked<[StoryDiscardReason]>([])
        let sawCommit = Locked(false)
        let messages = pair.bob.messages
        let guid = UUID().uuidString
        let processor = StoryFixture.processor(pair.bob) { reason in
            diagnostics.mutate { $0.append(reason) }
            sawCommit.mutate { $0 = (try? messages.isProcessed(guid: guid)) == true }
        }
        let coordinator = DeliveryCoordinator(processor: processor, messages: messages, client: pair.bob.server.client)
        let envelope = IncomingEnvelope(
            guid: guid,
            type: "story",
            sourceAci: pair.alice.aci,
            sourceDeviceId: 1,
            timestamp: StoryFixture.now,
            content: Data([0, 1, 2])
        )
        let result = await coordinator.handle(envelope)
        XCTAssertEqual(result, .ack)
        XCTAssertTrue(sawCommit.value)
        XCTAssertEqual(diagnostics.value, [.decryptionRefused])
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM messages"), 0)
        XCTAssertTrue(try StoryStore(database: pair.bob.database).records().isEmpty)
    }

    func testMailboxTransportFailureDoesNotRecordOrAcknowledgeTheStory() async throws {
        let root = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pair = try await DeliveryFixture.pair(in: root)
        pair.bob.server.on(DeliveryFixture.getMessages, RouteResponse(status: 503, body: Data()))
        let coordinator = DeliveryCoordinator(
            processor: StoryFixture.processor(pair.bob),
            messages: pair.bob.messages,
            client: pair.bob.server.client
        )
        do {
            _ = try await coordinator.drain()
            XCTFail("failed mailbox must remain a transport failure")
        } catch { XCTAssertEqual(error, .network) }
        XCTAssertTrue(DeliveryFixture.deletedGuids(pair.bob).isEmpty)
        XCTAssertEqual(try ProtocolFixture.rows(pair.bob.database, "SELECT COUNT(*) FROM processed_envelopes"), 0)
    }
}

private struct RefusingStoryObjectTransport: AttachmentObjectTransport {
    let calls = Locked(0)
    func put(fileAt _: URL, to _: URL, headers _: [String: String]) async throws(MsgrAPIError) {
        calls.mutate { $0 += 1 }
        throw .transport(URLError(.cannotConnectToHost))
    }

    func get(from _: URL) async throws(MsgrAPIError) -> URL {
        calls.mutate { $0 += 1 }
        throw .transport(URLError(.cannotConnectToHost))
    }
}
