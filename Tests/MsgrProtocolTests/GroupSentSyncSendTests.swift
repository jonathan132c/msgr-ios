import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.19-IOS AC1 (Jira MSGR-636, send half) over real parties: after Alice's phone (device 1) sends an ACCEPTED
/// group text or attachment, exactly ONE `sync` batch goes to `PUT /messages/{own aci}`, addressed to her OTHER
/// device only, whose entry decrypts under that device's identity to a `sentSync` naming the group by `groupId`
/// (docs/content-schema.md "Group sent sync"). Before the fix a group send produced no own-aci batch at all, so the
/// phone's group messages never showed on the linked desktop.
final class GroupSentSyncSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Long enough that finding its bytes in a ciphertext means a leak, never chance.
    private static let body = "a group sync body that ciphertext never contains by chance"
    /// `GET /devices`: the phone (1) and its linked device (2).
    private static let devices = [
        #"{"devices":[{"deviceId":1,"name":null,"created":1,"lastSeen":2},"#,
        #"{"deviceId":2,"name":null,"created":1,"lastSeen":2}]}"#,
    ].joined()

    /// The scenario plus Alice's linked device 2 (her aci and identity, its own store), served by `GET /keys` and
    /// listed by `GET /devices`.
    private struct Scene {
        let group: GroupScenario
        let device2: MessagingParty
        let conversationID: String
    }

    private func scene(ownBatch: RouteResponse = ProtocolFixture.accepted) async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let device2 = try MessagingFixture.party(
            "alice-desktop", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        alice.server.on("GET /v1/devices", .json(200, Self.devices))
        alice.server.replace(alice.putMessages(to: alice.aci), ownBatch)
        let conversationID = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        return Scene(group: group, device2: device2, conversationID: conversationID)
    }

    /// What device 2 decrypts from the one sync entry, padding removed, parsed as a JSON object.
    private func syncDocument(_ entry: OutgoingMessageBatch.Message, scene: Scene) throws -> [String: Any] {
        let alice = scene.group.alice.party
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: alice.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: alice.aci, deviceId: 2),
            sessionStore: scene.device2.party.store,
            identityStore: scene.device2.party.store,
            preKeyStore: scene.device2.party.store,
            signedPreKeyStore: scene.device2.party.store,
            kyberPreKeyStore: scene.device2.party.store,
            context: NullContext()
        )
        XCTAssertEqual(padded.count % 160, 0, "padded to a 160-byte multiple")
        let object = try JSONSerialization.jsonObject(with: ContentPadding.unpad(Data(padded)))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testAnAcceptedGroupTextSendsExactlyOneSentSyncNamingTheGroupToTheOtherOwnDevice() async throws {
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party

        let id = try await alice.sender.sendGroupText(
            conversationID: scene.conversationID, body: Self.body, groups: group.alice.groups
        )

        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "sent")
        let own = try alice.batches(to: alice.aci)
        XCTAssertEqual(own.count, 1, "expected exactly one own-aci sync batch after the group send")
        let sync = try XCTUnwrap(own.first)
        XCTAssertEqual(sync.messages.map(\.destinationDeviceId), [2], "only the OTHER own device, never device 1")
        XCTAssertEqual(sync.messages.map(\.type), ["sync"])
        XCTAssertEqual(sync.timestamp, try group.lastBatch().timestamp, "the copy carries the group message's time")
        let entry = try XCTUnwrap(sync.messages.first)
        XCTAssertNil(entry.content.range(of: Data(Self.body.utf8)), "the plaintext reached the server")

        let document = try syncDocument(entry, scene: scene)
        XCTAssertEqual(document["kind"] as? String, "sentSync")
        XCTAssertEqual(document["groupId"] as? String, group.id, "the copy does not name its group")
        XCTAssertNil(document["destinationAci"], "a group copy names no 1:1 destination")
        XCTAssertEqual((document["timestamp"] as? NSNumber)?.int64Value, sync.timestamp)
        let inner = try XCTUnwrap(document["content"] as? [String: Any])
        XCTAssertEqual(inner["kind"] as? String, "text")
        XCTAssertEqual(inner["body"] as? String, Self.body)
        XCTAssertEqual((inner["timestamp"] as? NSNumber)?.int64Value, sync.timestamp)
    }

    func testAnAcceptedGroupAttachmentSendsOneSentSyncNamingTheGroup() async throws {
        let root = try XCTUnwrap(directory)
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party
        let source = try OutgoingAttachmentSource(
            content: .data(AttachmentFixture.photo()), contentType: "image/jpeg", fileName: "IMG_0042.HEIC",
            durationMs: nil, viewOnce: false
        )
        let attachmentID = UUID().uuidString.lowercased()
        let prepared = try MessageSender.prepare(source)
        AttachmentFixture.scriptUpload(
            alice, id: attachmentID, contentLength: AttachmentLimits.sealedSize(plaintextCount: prepared.size)
        )
        let sender = AttachmentFixture.sender(for: alice, root: root)

        let id = try await sender.sendGroupAttachment(
            conversationID: scene.conversationID, body: "Floor plan", source: source, groups: group.alice.groups
        )

        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "sent")
        let own = try alice.batches(to: alice.aci)
        XCTAssertEqual(own.count, 1, "expected exactly one own-aci sync batch after the group attachment")
        let sync = try XCTUnwrap(own.first)
        XCTAssertEqual(sync.messages.map(\.destinationDeviceId), [2])
        XCTAssertEqual(sync.messages.map(\.type), ["sync"])
        let document = try syncDocument(XCTUnwrap(sync.messages.first), scene: scene)
        XCTAssertEqual(document["kind"] as? String, "sentSync")
        XCTAssertEqual(document["groupId"] as? String, group.id)
        XCTAssertNil(document["destinationAci"])
        let inner = try XCTUnwrap(document["content"] as? [String: Any])
        XCTAssertEqual(inner["kind"] as? String, "attachment")
        XCTAssertEqual(inner["groupId"] as? String, group.id)
        XCTAssertEqual(inner["body"] as? String, "Floor plan")
        let files = try XCTUnwrap(inner["attachments"] as? [[String: Any]])
        XCTAssertEqual(files.compactMap { $0["attachmentId"] as? String }, [attachmentID])
    }

    /// MSGR-11.229-IOS: a VIEW-ONCE group attachment is still sent to the group, but no own-device copy follows — the
    /// copy would hand the account's other devices the per-file key of a photo meant to be opened once, by the
    /// recipient only. Before the fix `sendGroupAttachment` synced every attachment, so one sync batch went out.
    func testAViewOnceGroupAttachmentSendsNoSentSync() async throws {
        let root = try XCTUnwrap(directory)
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party
        let source = try OutgoingAttachmentSource(
            content: .data(AttachmentFixture.photo()), contentType: "image/jpeg", fileName: "IMG_0043.HEIC",
            durationMs: nil, viewOnce: true
        )
        let attachmentID = UUID().uuidString.lowercased()
        let prepared = try MessageSender.prepare(source)
        AttachmentFixture.scriptUpload(
            alice, id: attachmentID, contentLength: AttachmentLimits.sealedSize(plaintextCount: prepared.size)
        )
        let sender = AttachmentFixture.sender(for: alice, root: root)

        let id = try await sender.sendGroupAttachment(
            conversationID: scene.conversationID, source: source, groups: group.alice.groups
        )

        XCTAssertFalse(id.isEmpty, "the accepted view-once send returns its message id")
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, 1, "the group batch went once")
        XCTAssertTrue(
            try alice.batches(to: alice.aci).isEmpty, "a view-once attachment's key was copied to the own devices"
        )
    }

    /// Best effort: the relay refusing the own-aci batch twice (the one retry spent) never fails the group send.
    func testARefusedSyncNeverFailsTheGroupSend() async throws {
        let scene = try await scene(ownBatch: .json(410, #"{"staleDevices":[2]}"#))
        let group = scene.group
        let alice = group.alice.party

        let id = try await alice.sender.sendGroupText(
            conversationID: scene.conversationID, body: "still sent", groups: group.alice.groups
        )

        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "sent")
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, 1, "the group batch went once")
        XCTAssertEqual(try alice.batches(to: alice.aci).count, 2, "the sync was tried, with exactly one retry")
    }

    /// A group send the relay refuses is not accepted: it stays pending and NO copy goes to the own devices.
    func testARefusedGroupSendSendsNoSync() async throws {
        let scene = try await scene()
        let group = scene.group
        let alice = group.alice.party
        alice.server.replace(group.putGroupMessages, .json(500, "{}"))

        do throws(MessageSendFailure) {
            try await alice.sender.sendGroupText(
                conversationID: scene.conversationID, body: "refused", groups: group.alice.groups
            )
            XCTFail("a refused group batch reported success")
        } catch {}

        XCTAssertTrue(try alice.batches(to: alice.aci).isEmpty, "a copy of an unaccepted group send went out")
    }
}
