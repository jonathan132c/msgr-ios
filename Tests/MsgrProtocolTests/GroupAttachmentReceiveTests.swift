import Foundation
import ImageIO
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.12-IOS AC2 / AC3 (Jira MSGR-640, receive half) over real parties: what Alice's group send produces, delivered
/// to Bob as the relay would (groupId-tagged), through his PRODUCTION `EnvelopeProcessor`. An active member's group
/// photo is an attachment row in the group conversation, pending until the ack, then downloaded (digest before
/// decrypt) and readable; a camera capture to a group lands the same way; no Unsupported row either way, and no 1:1
/// delivery receipt to the group sender. A non-member's, or one whose document names another group (or none), writes
/// no row. Before the fix `groupContent` mapped every attachment to an Unsupported system row.
final class GroupAttachmentReceiveTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice's attachment-capable sender, the group and Alice's group conversation.
    private struct Scene {
        let root: URL
        let group: GroupScenario
        let sender: MessageSender
        let conversationID: String

        var bob: GroupScenarioMember {
            group.bob
        }
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let sender = AttachmentFixture.sender(for: group.alice.party, root: root)
        let conversationID = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        return Scene(root: root, group: group, sender: sender, conversationID: conversationID)
    }

    private static func photo() throws -> OutgoingAttachmentSource {
        try OutgoingAttachmentSource(
            content: .data(AttachmentFixture.photo()), contentType: "image/jpeg", fileName: nil, durationMs: nil,
            viewOnce: false
        )
    }

    /// Scripts Alice's one upload for `source`; returns the attachment id.
    private func scriptUpload(_ scene: Scene, _ source: OutgoingAttachmentSource) throws -> String {
        let id = UUID().uuidString.lowercased()
        let prepared = try MessageSender.prepare(source)
        AttachmentFixture.scriptUpload(
            scene.group.alice.party, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: prepared.size)
        )
        return id
    }

    /// Bob processes Alice's 1:1 hand-offs (group key, sender key), then the last group batch; returns its outcome.
    private func deliverToBob(_ scene: Scene) async throws -> EnvelopeOutcome {
        for envelope in try scene.group.oneToOneEnvelopes(to: scene.bob) {
            _ = try await scene.bob.party.processor.process(envelope)
        }
        let envelope = try scene.group.groupEnvelope(scene.group.lastBatch(), to: scene.bob)
        return try await scene.bob.party.processor.process(envelope)
    }

    private func bobsGroupMessages(_ scene: Scene) throws -> [ConversationMessage] {
        guard let conversation = try scene.bob.groups.conversationID(groupID: scene.group.id) else { return [] }
        return try scene.bob.party.messages.snapshot(conversationID: conversation).messages
    }

    private func downloader(_ scene: Scene) -> AttachmentDownloader {
        let bob = scene.bob.party
        return AttachmentDownloader(
            messages: bob.messages,
            client: bob.server.client,
            transport: URLSessionAttachmentTransport(session: bob.server.session),
            store: AttachmentFixture.store(for: bob, root: scene.root)
        )
    }

    /// Sends a photo from Alice's composer path; returns the attachment id and the uploaded ciphertext.
    private func sendPhoto(_ scene: Scene) async throws -> (id: String, ciphertext: Data) {
        let source = try Self.photo()
        let id = try scriptUpload(scene, source)
        try await scene.sender.sendGroupAttachment(
            conversationID: scene.conversationID, body: "Floor plan", source: source, groups: scene.group.alice.groups
        )
        let put = scene.group.alice.party.server.requests("PUT \(AttachmentFixture.objectPath(id))")
        return try (id, XCTUnwrap(put.first?.httpBody))
    }

    // MARK: - AC2: an active member's attachment

    func testAMembersGroupPhotoIsStoredPendingThenDownloadsAndOpens() async throws {
        let scene = try await scene()
        let bob = scene.bob.party
        let sent = try await sendPhoto(scene)
        let receiptRoute = bob.putMessages(to: scene.group.alice.party.aci)
        let receiptsBefore = bob.server.requests(receiptRoute).count

        let outcome = try await deliverToBob(scene)

        // The SIGNAL the coordinator announces and downloads on (Handled(attachment: true)), not `.applied`.
        guard case let .storedAttachment(messageID, receipt) = outcome else {
            return XCTFail("a member's group attachment became \(outcome)")
        }
        XCTAssertEqual(receipt, .failed, "a group attachment earns no 1:1 delivery receipt")
        XCTAssertEqual(bob.server.requests(receiptRoute).count, receiptsBefore, "a 1:1 receipt reached the sender")
        let messages = try bobsGroupMessages(scene)
        XCTAssertEqual(messages.map(\.id), [messageID], "not exactly one row in the group conversation")
        XCTAssertFalse(messages.contains { $0.systemType == .unsupported }, "an Unsupported row was written")
        let row = try XCTUnwrap(messages.first)
        XCTAssertEqual(row.direction, .incoming)
        XCTAssertEqual(row.body, "Floor plan")
        XCTAssertEqual(row.attachments.map(\.state), [.pending], "downloaded inside the apply")
        XCTAssertEqual(row.attachments.first?.contentType, "image/jpeg")

        AttachmentFixture.scriptDownload(bob, id: sent.id, serving: RouteResponse(status: 200, body: sent.ciphertext))
        let conversation = try XCTUnwrap(scene.bob.groups.conversationID(groupID: scene.group.id))
        let report = await downloader(scene).downloadPending(conversationID: conversation)

        XCTAssertEqual(report, AttachmentDownloadReport(stored: 1))
        let stored = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(stored.state, .stored)
        let bytes = try AttachmentFixture.store(for: bob, root: scene.root).read(XCTUnwrap(stored.localFile))
        let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil), "the stored photo does not open")
        XCTAssertEqual(CGImageSourceGetCount(image), 1)
    }

    /// The download boundary stays a 1:1 attachment's: an unreachable object store leaves the row `pending` (with its
    /// key, retryable) ...
    func testAnUnreachableGroupDownloadStaysPending() async throws {
        let scene = try await scene()
        let bob = scene.bob.party
        let sent = try await sendPhoto(scene)
        guard case let .storedAttachment(messageID, _) = try await deliverToBob(scene) else {
            return XCTFail("the group attachment was not stored")
        }

        AttachmentFixture.scriptDownload(bob, id: sent.id, serving: .transportFailure)
        let offline = await downloader(scene).downloadPending()

        XCTAssertEqual(offline, AttachmentDownloadReport(deferred: 1))
        let row = try XCTUnwrap(bob.messages.attachments(messageID: messageID).first)
        XCTAssertEqual(row.state, .pending)
        XCTAssertNotNil(row.transportKey, "a retryable failure dropped the key")
    }

    /// ... while a tampered object fails its digest before any decrypt and reads "Couldn't open attachment" (`failed`).
    func testATamperedGroupDownloadFails() async throws {
        let scene = try await scene()
        let bob = scene.bob.party
        let sent = try await sendPhoto(scene)
        guard case let .storedAttachment(messageID, _) = try await deliverToBob(scene) else {
            return XCTFail("the group attachment was not stored")
        }

        var tampered = sent.ciphertext
        tampered[10] ^= 0x01
        AttachmentFixture.scriptDownload(bob, id: sent.id, serving: RouteResponse(status: 200, body: tampered))
        let report = await downloader(scene).downloadPending()
        XCTAssertEqual(report, AttachmentDownloadReport(failed: 1))
        XCTAssertEqual(try bob.messages.attachments(messageID: messageID).first?.state, .failed)
    }

    /// A camera capture sent to the group (MSGR-31.14-IOS's pipeline) lands as the same attachment row.
    func testACameraCaptureSentToTheGroupRendersAsAnAttachmentNotUnsupported() async throws {
        let scene = try await scene()
        let source = try Self.photo()
        _ = try scriptUpload(scene, source)
        let sent = try await scene.sender.sendCaptureToMany(
            source, caption: nil, conversationIDs: [scene.conversationID], myStory: false, hd: false,
            groups: scene.group.alice.groups
        )
        XCTAssertEqual(sent.failedConversationIDs, [])

        let outcome = try await deliverToBob(scene)

        guard case .storedAttachment = outcome else { return XCTFail("the group capture became \(outcome)") }
        let messages = try bobsGroupMessages(scene)
        XCTAssertEqual(messages.count, 1)
        XCTAssertFalse(messages.contains { $0.systemType == .unsupported }, "the capture showed as Unsupported")
        XCTAssertEqual(messages.first?.attachments.count, 1)
    }

    func testSelectedGroupVideoExpiresUnreadAndStillDownloadsAsVideo() async throws {
        let scene = try await scene()
        let original = try await StoryMovieFixture.movie(in: scene.root, location: nil)
        let id = UUID().uuidString.lowercased()
        let alice = scene.group.alice.party
        AttachmentFixture.scriptUpload(alice, id: id, contentLength: Int64(original.count))
        try await scene.sender.sendGroupAttachment(
            conversationID: scene.conversationID, source: OutgoingAttachmentSource(
                content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: nil,
                viewOnce: false, isExpiringVideo: true
            ), groups: scene.group.alice.groups
        )

        guard case let .storedAttachment(messageID, _) = try await deliverToBob(scene) else {
            return XCTFail("The group member did not receive a video")
        }
        let row = try XCTUnwrap(bobsGroupMessages(scene).first)
        let deadline = row.timestamp + 86_400_000
        XCTAssertEqual(row.expiresAt, deadline)
        XCTAssertEqual(row.attachments.first?.presentation, .video)
        let put = try XCTUnwrap(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let bob = scene.bob.party
        try AttachmentFixture.scriptDownload(
            bob,
            id: id,
            serving: RouteResponse(status: 200, body: XCTUnwrap(put.httpBody))
        )
        let report = await downloader(scene).downloadPending()
        XCTAssertEqual(report, AttachmentDownloadReport(stored: 1))
        XCTAssertEqual(
            try bob.messages.deleteExpired(now: Date(timeIntervalSince1970: Double(deadline) / 1000)),
            [messageID]
        )
        XCTAssertTrue(try bobsGroupMessages(scene).isEmpty)
    }

    // MARK: - AC3: no row

    /// Bob's confirmed roster no longer lists Alice: her group attachment writes nothing (only the guid is recorded).
    func testANonMembersGroupAttachmentWritesNoRow() async throws {
        let scene = try await scene()
        _ = try await sendPhoto(scene)
        for envelope in try scene.group.oneToOneEnvelopes(to: scene.bob) {
            _ = try await scene.bob.party.processor.process(envelope)
        }
        let held = try scene.bob.groups.group(id: scene.group.id)
        _ = try scene.bob.groups.save(GroupRecord(
            id: scene.group.id, key: held?.key, revision: 2, name: GroupScenario.name,
            members: [scene.group.bob, scene.group.carol].map { GroupMember(aci: $0.party.aci, role: .member) }
        ))
        let envelope = try scene.group.groupEnvelope(scene.group.lastBatch(), to: scene.bob)

        let outcome = try await scene.bob.party.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try scene.bob.party.messages.isProcessed(guid: envelope.guid), "a redelivery would apply it")
        XCTAssertEqual(try bobsGroupMessages(scene), [], "a non-member's attachment wrote a row")
    }

    /// Sent through THIS group's sender key, a document naming another group — or no group — writes nothing anywhere.
    func testAGroupAttachmentNamingAnotherGroupOrNoneWritesNoRow() async throws {
        let scene = try await scene()
        let record = try XCTUnwrap(scene.group.alice.groups.group(id: scene.group.id))
        let elsewhere = UUID().uuidString.lowercased()
        let file = ContentDocument.Attachment(
            attachmentId: UUID().uuidString.lowercased(), contentType: "image/jpeg",
            digest: Data(repeating: 3, count: 32), duration: nil, fileName: nil, height: nil,
            key: Data(repeating: 1, count: 32), nonce: Data(repeating: 2, count: 12), size: 10, viewOnce: false,
            width: nil
        )
        for (index, named) in [elsewhere, nil].enumerated() {
            let timestamp = Int64(1_800_000_000_000 + index)
            try await scene.group.alice.party.sender.submitGroup(
                .attachment(timestamp: timestamp, body: nil, attachments: [file], groupId: named),
                timestamp: timestamp, record: record, groups: scene.group.alice.groups, keys: .distribute
            )
            if index == 0 {
                // The 1:1 hand-offs (group key, sender key) once; the second send hands out nothing new.
                for envelope in try scene.group.oneToOneEnvelopes(to: scene.bob) {
                    _ = try await scene.bob.party.processor.process(envelope)
                }
            }

            let outcome = try await scene.bob.party.processor.process(
                scene.group.groupEnvelope(scene.group.lastBatch(), to: scene.bob)
            )

            XCTAssertEqual(outcome, .applied(.ignored), String(describing: named))
            XCTAssertEqual(try bobsGroupMessages(scene), [], "a row was written for \(String(describing: named))")
            XCTAssertNil(try scene.bob.groups.group(id: elsewhere), "the named group was created")
        }
    }
}
