import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Counts the real preview-candidate inputs, which must stay off the main thread.
private final class PreviewInputReads: @unchecked Sendable {
    private let lock = NSLock()
    private var previews = 0
    private var appLocks = 0

    var counts: [Int] {
        lock.withLock { [previews, appLocks] }
    }

    func readPreviews() -> Bool? {
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { previews += 1 }
        return true
    }

    func readAppLock() -> Bool? {
        XCTAssertFalse(Thread.isMainThread)
        lock.withLock { appLocks += 1 }
        return false
    }
}

/// Counts the extension-notified reads `DeliveryModel` runs, traced on the store's one connection.
private final class ExtensionNotifiedReads: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0

    var count: Int {
        lock.withLock { reads }
    }

    /// Installs the trace on `fixture`'s one connection. Nonisolated: the trace runs on the database queue, never
    /// the main actor a closure formed in a `@MainActor` test would be isolated to.
    nonisolated static func trace(_ fixture: VoIPPushFixture) -> ExtensionNotifiedReads {
        let reads = ExtensionNotifiedReads()
        fixture.bob.database.queue.inDatabase { db in
            db.trace { event in reads.record(String(describing: event)) }
        }
        return reads
    }

    private func record(_ sql: String) {
        guard sql.contains("SELECT EXISTS (SELECT 1 FROM extension_notified") else { return }
        lock.withLock { reads += 1 }
    }
}

@MainActor
private extension DeliveryModelCoalescingTests {
    func makeDelivery(
        _ fixture: VoIPPushFixture,
        notifier: RecordingNotifier,
        reads: PreviewInputReads,
        previews: (@Sendable () -> Bool?)? = nil,
        onStored: @escaping @Sendable (String, MessageStore) async -> Void = { _, _ in }
    ) -> DeliveryModel {
        let bob = fixture.bob
        return DeliveryModel(
            client: bob.server.client,
            makeParts: { hooks in
                let store = MsgrSignalProtocolStore(database: bob.database, keychain: bob.keychain)
                let messages = MessageStore(database: bob.database)
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: bob.server.client),
                    localAci: bob.credential.aci, localDeviceId: bob.credential.deviceId
                )
                return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                    processor: processor, messages: messages, client: bob.server.client,
                    afterDrain: hooks.afterDrain,
                    onNewText: { id in
                        await onStored(id, messages)
                        await hooks.onNewText(id)
                    }
                ), messages: messages)
            },
            notifier: notifier,
            messagePreviews: previews ?? { reads.readPreviews() },
            storedAppLock: { reads.readAppLock() }
        )
    }

    func titleConversation(
        _ fixture: VoIPPushFixture,
        aci: String? = nil,
        title: String = "  Mara  "
    ) throws -> String {
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: aci ?? fixture.aliceAci)
        try fixture.bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: [title, conversation])
        }
        return conversation
    }

    func assertSystemBacklog(_ type: SystemMessageType) async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let conversation = try titleConversation(fixture)
        var envelopes: [IncomingEnvelope] = []
        for index in 0 ..< 4 {
            switch type {
            case .undecryptable:
                envelopes.append(IncomingEnvelope(
                    guid: UUID().uuidString.lowercased(), type: "ciphertext", sourceAci: fixture.aliceAci,
                    sourceDeviceId: 1, timestamp: fixture.clock.milliseconds + Int64(index),
                    content: Data(repeating: UInt8(0x24 + index), count: 64)
                ))
            case .unsupported:
                try await envelopes.append(fixture.sealedUnsupported())
            case .droppedContent:
                try await envelopes.append(fixture.sealedRejectedEdit())
            default:
                XCTFail("This helper only serves the three notification system-row types")
                return
            }
        }
        try fixture.serve(envelopes)
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads)
        let extensionReads = ExtensionNotifiedReads.trace(fixture)

        let receivedText = try await delivery.handlePush()

        XCTAssertFalse(receivedText, "system rows retain their drain classification")
        XCTAssertEqual(
            extensionReads.count, 2,
            "only the admitted row reads extension_notified (its preflight and final check); a coalesced titled row "
                + "stops after its title lookup"
        )
        let rows = try fixture.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows.count, envelopes.count)
        XCTAssertEqual(rows.compactMap(\.systemType), Array(repeating: type, count: envelopes.count))
        for envelope in envelopes {
            XCTAssertTrue(try fixture.messages.isProcessed(guid: envelope.guid))
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        }
        XCTAssertEqual(notifier.titles, ["Mara"], "coalescing uses the normalized title")
        XCTAssertEqual(notifier.messageIDs, try [XCTUnwrap(rows.first?.id)], "the first row keeps its tap route")
        XCTAssertEqual(notifier.previews, [nil], "system rows post the generic New message body")
        XCTAssertEqual(notifier.silents, [false], "the first and only banner owns the wake's sound")
        XCTAssertEqual(reads.counts, [1, 1], "coalesced system rows must skip preview preparation")
        for row in rows {
            // MSGR-4.27-IOS: the wake's banner covers every coalesced row, so no later alert push re-announces one.
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: row.id), "a coalesced row was unmarked")
        }
    }
}

/// MSGR-11.97-IOS: coalesced rows still commit and ack, without preparing a preview for every row in the backlog.
/// Since MSGR-4.27-IOS an alert push's drain posts no app banner, so these run silent / legacy wakes (`handlePush()`).
@MainActor
final class DeliveryModelCoalescingTests: XCTestCase {
    func testSuppressedUndecryptableRowsSkipPreviewPreparation() async throws {
        try await assertSystemBacklog(.undecryptable)
    }

    func testSuppressedUnsupportedRowsSkipPreviewPreparation() async throws {
        try await assertSystemBacklog(.unsupported)
    }

    func testSuppressedDroppedContentRowsSkipPreviewPreparation() async throws {
        try await assertSystemBacklog(.droppedContent)
    }

    func testFinalDisplayTitleCoalescesAcrossConversationsAndEachAdmittedBannerSounds() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let firstConversation = try titleConversation(fixture)
        let sameTitleAci = UUID().uuidString.lowercased()
        let sameTitleConversation = try titleConversation(fixture, aci: sameTitleAci, title: "Mara")
        let otherAci = UUID().uuidString.lowercased()
        let otherConversation = try titleConversation(fixture, aci: otherAci, title: "Jonas")
        let first = try await fixture.sealedUnsupported()
        let repeated = try await fixture.sealedUnsupported()
        let sameTitle = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(), type: "ciphertext", sourceAci: sameTitleAci, sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds, content: Data(repeating: 0x24, count: 64)
        )
        let other = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(), type: "ciphertext", sourceAci: otherAci, sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds, content: Data(repeating: 0x25, count: 64)
        )
        let envelopes = [first, repeated, sameTitle, other]
        try fixture.serve(envelopes)
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads)

        let receivedText = try await delivery.handlePush()

        XCTAssertFalse(receivedText, "system rows retain their drain classification")
        let firstRows = try fixture.messages.snapshot(conversationID: firstConversation).messages
        let sameTitleRows = try fixture.messages.snapshot(conversationID: sameTitleConversation).messages
        let otherRows = try fixture.messages.snapshot(conversationID: otherConversation).messages
        XCTAssertEqual(firstRows.compactMap(\.systemType), [.unsupported, .unsupported])
        XCTAssertEqual(sameTitleRows.compactMap(\.systemType), [.undecryptable])
        XCTAssertEqual(otherRows.compactMap(\.systemType), [.undecryptable])
        XCTAssertEqual(notifier.titles, ["Mara", "Jonas"], "final display titles coalesce across conversations")
        XCTAssertEqual(notifier.messageIDs, try [XCTUnwrap(firstRows.first?.id), XCTUnwrap(otherRows.first?.id)])
        XCTAssertEqual(notifier.previews, [nil, nil], "each admitted system row keeps its generic body")
        // MSGR-4.27-IOS: an app banner is never beside an alert push's own presentation, so each one sounds.
        XCTAssertEqual(notifier.silents, [false, false], "each admitted banner of a silent wake sounds")
        XCTAssertEqual(reads.counts, [2, 2], "each admitted title prepares one preview candidate")
        for envelope in envelopes {
            XCTAssertTrue(try fixture.messages.isProcessed(guid: envelope.guid))
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        }
    }

    func testCoalescedTextSkipsPreviewPreparation() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let conversation = try titleConversation(fixture)
        let first = try await fixture.sealedText("First preview")
        let second = try await fixture.sealedText("Suppressed preview")
        try fixture.serve([first, second])
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads)

        let received = try await delivery.handlePush()

        XCTAssertTrue(received)
        let rows = try fixture.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows.compactMap(\.body), ["First preview", "Suppressed preview"])
        XCTAssertEqual(notifier.messageIDs, try [XCTUnwrap(rows.first?.id)])
        XCTAssertEqual(notifier.previews, ["First preview"], "the first admitted text retains its preview")
        XCTAssertEqual(notifier.silents, [false])
        XCTAssertEqual(reads.counts, [1, 1])
        for row in rows {
            XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: row.id), "covered, so marked")
        }
        for envelope in [first, second] {
            XCTAssertTrue(try fixture.messages.isProcessed(guid: envelope.guid))
            XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        }
    }

    func testConcurrentLookupsStillAdmitOnlyOneBanner() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let conversation = try titleConversation(fixture)
        let ids = [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()]
        for (index, id) in ids.enumerated() {
            try ConversationStore(database: fixture.bob.database).insertMessage(NewMessage(
                id: id, conversationID: conversation, timestamp: Int64(index + 1),
                body: "Concurrent preview", direction: .incoming
            ))
        }
        try fixture.serve([])
        let wakeEntered = expectation(description: "the wake parked its mailbox GET")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { wakeEntered.fulfill() }
        let previewsEntered = expectation(description: "both notification lookups entered preview preparation")
        previewsEntered.expectedFulfillmentCount = 2
        let releasePreviews = DispatchSemaphore(value: 0)
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads, previews: {
            let value = reads.readPreviews()
            previewsEntered.fulfill()
            XCTAssertEqual(releasePreviews.wait(timeout: .now() + 5), .success, "release the held preview lookup")
            return value
        })
        let wake = Task { try await delivery.handlePush() }
        await fulfillment(of: [wakeEntered], timeout: 2)
        let first = Task { await delivery.newText(messageID: ids[0]) }
        let second = Task { await delivery.newText(messageID: ids[1]) }
        await fulfillment(of: [previewsEntered], timeout: 2)
        releasePreviews.signal()
        releasePreviews.signal()
        await first.value
        await second.value
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        let received = try await wake.value

        XCTAssertFalse(received, "the held drain itself had an empty mailbox")
        XCTAssertEqual(reads.counts, [2, 2], "preflight does not reserve a title while preview work is suspended")
        XCTAssertEqual(notifier.titles, ["Mara"], "final admission rejects the other suspended lookup")
        XCTAssertEqual(notifier.messageIDs.count, 1)
        XCTAssertTrue(try ids.contains(XCTUnwrap(notifier.messageIDs.first)))
        XCTAssertEqual(notifier.previews, ["Concurrent preview"])
        XCTAssertEqual(notifier.silents, [false], "preflight never consumes the wake's first sound")
    }

    func testExtensionNotifiedRowDoesNotConsumeAdmissionOrSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let conversation = try titleConversation(fixture)
        let first = try await fixture.sealedText("Extension announced")
        let second = try await fixture.sealedText("App announced")
        try fixture.serve([first, second])
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads, onStored: { id, messages in
            if (try? messages.notificationPreview(messageID: id)) == "Extension announced" {
                do {
                    try messages.markExtensionNotified(messageIDs: [id])
                } catch {
                    XCTFail("Failed to mark the row as extension-notified: \(error)")
                }
            }
        })

        _ = try await delivery.handlePush()

        let rows = try fixture.messages.snapshot(conversationID: conversation).messages
        let announced = try XCTUnwrap(rows.first { $0.body == "Extension announced" }?.id)
        let appAnnounced = try XCTUnwrap(rows.first { $0.body == "App announced" }?.id)
        XCTAssertTrue(try fixture.messages.wasExtensionNotified(messageID: announced))
        XCTAssertEqual(notifier.messageIDs, [appAnnounced])
        XCTAssertEqual(notifier.previews, ["App announced"])
        XCTAssertEqual(notifier.silents, [false])
        XCTAssertEqual(reads.counts, [1, 1], "the extension's row needs no preview work")
    }

    func testNextWakeNotifiesAgain() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        _ = try titleConversation(fixture)
        let first = try await fixture.sealedText("First wake")
        let second = try await fixture.sealedText("Next wake")
        try fixture.serve([first])
        try fixture.serve([second])
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads)

        _ = try await delivery.handlePush()
        _ = try await delivery.handlePush()

        XCTAssertEqual(notifier.titles, ["Mara", "Mara"])
        XCTAssertEqual(notifier.previews, ["First wake", "Next wake"])
        XCTAssertEqual(notifier.silents, [false, false], "each wake's first banner sounds")
        XCTAssertEqual(reads.counts, [2, 2])

        // MSGR-4.27-IOS: outside a wake a callback for an already announced message posts nothing more.
        try await delivery.newText(messageID: XCTUnwrap(notifier.messageIDs.last))
        XCTAssertEqual(notifier.previews, ["First wake", "Next wake"])
        XCTAssertEqual(reads.counts, [2, 2])
    }

    func testFailedWakeResetsAdmissionAndSound() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        _ = try titleConversation(fixture)
        let first = try await fixture.sealedText("Before failure")
        let second = try await fixture.sealedText("After failure")
        let otherAci = UUID().uuidString.lowercased()
        _ = try titleConversation(fixture, aci: otherAci, title: "Jonas")
        let other = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(), type: "ciphertext", sourceAci: otherAci, sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds, content: Data(repeating: 0x24, count: 64)
        )
        let page = try MsgrWire.makeEncoder().encode(IncomingEnvelopeList(messages: [first], more: true))
        fixture.bob.server.on(VoIPPushFixture.getMessages, RouteResponse(status: 200, body: page), .transportFailure)
        fixture.bob.server.on("DELETE /v1/messages/\(first.guid)", RouteResponse(status: 204, body: Data()))
        try fixture.serve([second, other])
        let reads = PreviewInputReads()
        let notifier = RecordingNotifier()
        let delivery = makeDelivery(fixture, notifier: notifier, reads: reads)

        do {
            _ = try await delivery.handlePush()
            XCTFail("the second GET must fail after the first banner")
        } catch {
            XCTAssertEqual(error as? DeliveryFailure, .network)
        }
        // A second wake follows the failed one. Both of its distinct titles must sound.
        _ = try await delivery.handlePush()

        XCTAssertEqual(notifier.titles, ["Mara", "Mara", "Jonas"], "a failed wake forgets its admitted title")
        XCTAssertEqual(notifier.previews, ["Before failure", "After failure", nil])
        XCTAssertEqual(notifier.silents, [false, false, false], "every admitted banner sounds")
        XCTAssertEqual(reads.counts, [3, 3])
    }
}
