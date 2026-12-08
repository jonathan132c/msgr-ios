import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.12-IOS AC1 (Jira MSGR-640, send half) over real parties: Alice's composer photo to Tenants Union goes through
/// the shell's group path, `GroupManager.sendAttachment` (roster refresh first) → `MessageSender.sendGroupAttachment`:
/// ONE upload, ONE `PUT /groups/{id}/messages` of `ciphertext` items whose decrypted document is an `attachment`
/// naming the group, no 1:1 envelope carrying it, and the row reaches `sent`. Before the fix the same send resolved a
/// 1:1 recipient and threw `.conversationNotFound` for every group.
final class GroupAttachmentSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The scenario plus Alice's attachment-capable sender and the shell's manager over it.
    private struct Scene {
        let group: GroupScenario
        let manager: GroupManager
        let conversationID: String
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let manager = GroupManager(
            groups: group.alice.groups,
            sender: AttachmentFixture.sender(for: alice, root: root),
            client: alice.server.client
        )
        let conversationID = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        return Scene(group: group, manager: manager, conversationID: conversationID)
    }

    /// `GET /groups/{id}` answers the created roster (Alice admin, Bob and Carol members) sealed under the group key.
    private func serveRoster(_ group: GroupScenario) throws {
        let key = try XCTUnwrap(group.alice.groups.group(id: group.id)?.key)
        let served = try GroupResponse(
            id: group.id,
            revision: 1,
            members: [
                GroupMemberWire(aci: group.alice.party.aci, role: "admin"),
                GroupMemberWire(aci: group.bob.party.aci, role: "member"),
                GroupMemberWire(aci: group.carol.party.aci, role: "member"),
            ],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: GroupStateCipher.seal(GroupState(name: GroupScenario.name, description: ""), key: key),
            inviteLinkApproval: false
        )
        try group.alice.party.server.on(
            "GET /v1/groups/\(group.id)",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
        )
    }

    private static func photoSource() throws -> OutgoingAttachmentSource {
        try OutgoingAttachmentSource(
            content: .data(AttachmentFixture.photo()), contentType: "image/jpeg", fileName: "IMG_0042.HEIC",
            durationMs: nil, viewOnce: false
        )
    }

    /// Scripts the one upload for `source`; returns the minted attachment id.
    private func scriptUpload(_ party: MessagingParty, _ source: OutgoingAttachmentSource) throws -> String {
        let id = UUID().uuidString.lowercased()
        let prepared = try MessageSender.prepare(source)
        AttachmentFixture.scriptUpload(
            party, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: prepared.size)
        )
        return id
    }

    /// What `member` decrypts from the last group batch (its 1:1 envelopes processed first), padding removed.
    private func decryptLastBatch(_ group: GroupScenario, as member: GroupScenarioMember) async throws -> Data {
        for envelope in try group.oneToOneEnvelopes(to: member) {
            _ = try await member.party.processor.process(envelope)
        }
        let batch = try group.lastBatch()
        let content = try XCTUnwrap(batch.messages.first { $0.destinationAci == member.party.aci }?.content)
        return try ContentPadding.unpad(Data(groupDecrypt(
            content,
            from: ProtocolAddress(name: group.alice.party.aci, deviceId: UInt32(group.alice.party.deviceId)),
            store: member.party.party.store,
            context: NullContext()
        )))
    }

    func testAComposerPhotoToAGroupIsOneUploadOneGroupBatchAndReachesSent() async throws {
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party
        try serveRoster(group)
        let source = try Self.photoSource()
        let id = try scriptUpload(alice, source)
        let batchesBefore = alice.server.requests(group.putGroupMessages).count

        let messageID = try await scene.manager.sendAttachment(
            conversationID: scene.conversationID, body: "Floor plan", source: source
        )

        XCTAssertEqual(alice.server.requests(AttachmentFixture.uploadURLRoute).count, 1, "one upload-url")
        XCTAssertEqual(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").count, 1, "one object PUT")
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, batchesBefore + 1, "one group batch")
        let batch = try group.lastBatch()
        XCTAssertEqual(Set(batch.messages.map(\.destinationAci)), [group.bob.party.aci, group.carol.party.aci])
        XCTAssertEqual(batch.messages.map(\.type), ["ciphertext", "ciphertext"])
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: messageID), "sent")

        let plaintext = try await decryptLastBatch(group, as: group.carol)
        guard case let .attachment(timestamp, body, files, _, groupId) = ContentDocument.decode(plaintext) else {
            return XCTFail("the group batch did not carry an attachment document")
        }
        XCTAssertEqual(groupId, group.id, "the document does not name its group")
        XCTAssertEqual(timestamp, batch.timestamp)
        XCTAssertEqual(body, "Floor plan")
        XCTAssertEqual(files.map(\.attachmentId), [id])
        XCTAssertEqual(files.first?.contentType, "image/jpeg", "the photo was not re-encoded without metadata")
        XCTAssertEqual(files.first?.fileName, "IMG_0042.jpg")
    }

    /// Offline (the roster cannot be refreshed) while this device's sender key is still owed: `.network`, and nothing
    /// is uploaded, stored or sent.
    func testAnUnconfirmedRosterWithAnOwedSenderKeyUploadsNothing() async throws {
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.senderKeyDistributed, false)
        let source = try Self.photoSource()
        _ = try scriptUpload(alice, source)
        let batches = alice.server.requests(group.putGroupMessages).count

        do throws(MessageSendFailure) {
            try await scene.manager.sendAttachment(conversationID: scene.conversationID, source: source)
            XCTFail("a group attachment left without a confirmed roster")
        } catch {
            XCTAssertEqual(error, .network)
        }

        XCTAssertTrue(alice.server.requests(AttachmentFixture.uploadURLRoute).isEmpty, "an upload left anyway")
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, batches)
        let rows = try alice.messages.snapshot(conversationID: scene.conversationID).messages
        XCTAssertFalse(rows.contains { !$0.attachments.isEmpty }, "a row was stored for a refused send")
    }

    /// A conversation that is not a group this account holds sends nothing through the group path.
    func testAConversationThatIsNoGroupSendsNothing() async throws {
        let scene = try await scene()
        let alice = scene.group.alice.party
        let source = try Self.photoSource()
        let sender = try AttachmentFixture.sender(for: alice, root: XCTUnwrap(directory))

        do throws(MessageSendFailure) {
            try await sender.sendGroupAttachment(
                conversationID: "not-a-group", source: source, groups: scene.group.alice.groups
            )
            XCTFail("a group attachment went to a conversation that is no group")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
        XCTAssertTrue(alice.server.requests(AttachmentFixture.uploadURLRoute).isEmpty)
    }
}
