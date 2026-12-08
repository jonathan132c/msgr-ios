import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.16-IOS: a group photo set on desktop reaches iOS on its next group refresh. The relay serves desktop's own
/// sealed state and blob (Tests/Fixtures/group-avatar-vector-v1.json); `GroupManager.refresh` downloads, opens and
/// stores the photo, and the chat list, the conversation header's snapshot and Group info's snapshot all carry the
/// same bytes. A removal clears it; a failed download and a blob that does not open are distinct failures that keep
/// the previous photo; a state that does not open touches nothing.
final class GroupManagerAvatarTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// One device holding the vector's group (key 0x66…), this account its only admin.
    struct Rig {
        let party: MessagingParty
        let groups: GroupStore
        let manager: GroupManager
        let vector: GroupAvatarCipherTests.Vector
        /// The manager's clock, which the photo pass's retry backoff reads.
        let now: Locked<Date>
        let groupID = "4f0d2a6c-8b3e-4c71-a95d-6e1f2b3c4d5a"

        /// `refresh`, then every photo pass it scheduled (it never waits for one itself).
        @discardableResult
        func refreshAndSettle() async throws -> GroupRecord {
            let refreshed = try await manager.refresh(groupID: groupID)
            await manager.settleAvatars()
            return refreshed
        }

        func advance(by seconds: TimeInterval) {
            now.mutate { $0 = $0.addingTimeInterval(seconds) }
        }

        var conversationID: String {
            get throws {
                try XCTUnwrap(groups.conversationID(groupID: groupID))
            }
        }

        /// `GET /groups/{id}` answers `state` (desktop's sealed bytes) at `revision`.
        func serve(state: Data, revision: Int = 2) throws {
            let served = GroupResponse(
                id: groupID,
                revision: revision,
                members: [GroupMemberWire(aci: party.aci, role: "admin")],
                permissions: GroupManager.wire(.defaults),
                stateCiphertext: state,
                inviteLinkApproval: false
            )
            try party.server.replace(
                "GET /v1/groups/\(groupID)",
                RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
            )
        }

        /// The download-url route and the object GET answer `blob` for the vector's attachment id.
        func serveBlob(_ response: RouteResponse) {
            AttachmentFixture.scriptDownload(party, id: vector.attachmentId, serving: response)
        }

        var downloads: Int {
            party.server.requests("GET /v1/attachments/\(vector.attachmentId)/download-url").count
        }
    }

    func makeRig(storedAvatarId: String? = nil) throws -> Rig {
        let party = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let vector = try GroupAvatarCipherTests.Vector.load()
        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let rig = Rig(
            party: party,
            groups: groups,
            manager: GroupManager(
                groups: groups,
                sender: party.sender,
                client: party.server.client,
                clock: PreKeyClock { now.value }
            ),
            vector: vector,
            now: now
        )
        try groups.save(GroupRecord(
            id: rig.groupID,
            key: vector.groupKey,
            revision: 1,
            name: "Tenants Union",
            description: "Building updates and meeting notes",
            avatarAttachmentId: storedAvatarId,
            members: [GroupMember(aci: party.aci, role: .admin)]
        ))
        return rig
    }

    // MARK: - AC1: a desktop-set photo shows after the next refresh

    /// Red before MSGR-6.16-IOS: the refresh stored the id and nothing ever downloaded or decoded the photo.
    func testRefreshStoresDesktopSetAvatar() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 200, body: rig.vector.blob))

        let refreshed = try await rig.refreshAndSettle()

        XCTAssertEqual(refreshed.avatarAttachmentId, rig.vector.attachmentId)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg, "not desktop's bytes")
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.attachmentId, rig.vector.attachmentId)
        let conversation = try rig.conversationID
        let entry = try XCTUnwrap(rig.party.conversations.snapshot(ChatListQuery()).entries.first {
            $0.id == conversation
        })
        XCTAssertEqual(entry.avatar, rig.vector.jpeg, "the chat row did not get the group photo")
        XCTAssertEqual(
            try rig.party.messages.snapshot(conversationID: conversation).peerAvatar,
            rig.vector.jpeg,
            "the conversation header did not get the group photo"
        )
        XCTAssertEqual(
            try rig.groups.info(conversationID: conversation, localAci: rig.party.aci).avatar,
            rig.vector.jpeg,
            "Group info did not get the group photo"
        )
        let objectGets = rig.party.server.requests("GET \(AttachmentFixture.objectPath(rig.vector.attachmentId))")
        XCTAssertEqual(objectGets.count, 1)
        XCTAssertNil(objectGets.first?.value(forHTTPHeaderField: "Authorization"), "the device credential left")
    }

    /// The stored photo's id equals the state's: a second refresh costs no download.
    func testAnUnchangedPhotoIsNotDownloadedAgain() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 200, body: rig.vector.blob))
        try await rig.refreshAndSettle()

        try await rig.refreshAndSettle()

        XCTAssertEqual(rig.downloads, 1)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg)
    }

    // MARK: - Failures keep the previous photo, each on its own path

    func testAFailedDownloadKeepsThePreviousPhotoAndRetriesAfterTheBackoff() async throws {
        let rig = try makeRig()
        let previous = GroupAvatar(jpeg: Data([0xFF, 0xD8, 0x01]), attachmentId: Self.previousId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: previous.jpeg, attachmentId: previous.attachmentId)
        rig.serveBlob(RouteResponse(status: 500))

        let outcome = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )

        XCTAssertEqual(outcome, .downloadFailed)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID), previous, "a failed download changed the photo")
        rig.party.server.replace(
            "GET \(AttachmentFixture.objectPath(rig.vector.attachmentId))",
            RouteResponse(status: 200, body: rig.vector.blob)
        )
        let early = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )
        XCTAssertEqual(early, .backingOff, "a failed id was fetched again before its backoff")
        XCTAssertEqual(rig.downloads, 1)
        rig.advance(by: GroupManager.avatarRetryBase)
        let retried = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )
        XCTAssertEqual(retried, .stored, "the failed download was not retried")
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg)
    }

    /// A flipped byte in the blob: the AEAD refuses it, distinct from a download failure and never a removal.
    func testABlobThatDoesNotOpenKeepsThePreviousPhoto() async throws {
        let rig = try makeRig()
        let previous = GroupAvatar(jpeg: Data([0xFF, 0xD8, 0x02]), attachmentId: Self.previousId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: previous.jpeg, attachmentId: previous.attachmentId)
        var tampered = rig.vector.blob
        tampered[tampered.index(tampered.startIndex, offsetBy: 40)] ^= 0x01
        rig.serveBlob(RouteResponse(status: 200, body: tampered))

        let outcome = await rig.manager.refreshAvatar(
            groupID: rig.groupID,
            key: rig.vector.groupKey,
            attachmentId: rig.vector.attachmentId
        )

        XCTAssertEqual(outcome, .undecryptable)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID), previous, "an unopenable blob changed the photo")
    }

    /// A state that does not open under the key (the relay serving garbage) is not a removal: nothing is cleared.
    func testAStateThatDoesNotOpenTouchesNothing() async throws {
        let rig = try makeRig(storedAvatarId: loadedId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: rig.vector.jpeg, attachmentId: rig.vector.attachmentId)
        var garbage = rig.vector.stateRemoved
        garbage[garbage.index(garbage.startIndex, offsetBy: 20)] ^= 0x01
        try rig.serve(state: garbage)

        try await rig.refreshAndSettle()

        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg)
        XCTAssertFalse(rig.party.server.requests.contains { $0.url?.path().contains("attachments") == true })
    }

    // MARK: - AC3: removed on any client -> initials again

    /// Red before MSGR-6.16-IOS: there was no stored photo to clear.
    func testARemovalClearsThePhotoFromEverySurface() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 200, body: rig.vector.blob))
        try await rig.refreshAndSettle()
        XCTAssertNotNil(try rig.groups.avatar(groupID: rig.groupID))
        try rig.serve(state: rig.vector.stateRemoved, revision: 3)

        let refreshed = try await rig.refreshAndSettle()

        XCTAssertNil(refreshed.avatarAttachmentId)
        XCTAssertNil(try rig.groups.avatar(groupID: rig.groupID), "the removed photo stayed")
        let conversation = try rig.conversationID
        let entry = try XCTUnwrap(rig.party.conversations.snapshot(ChatListQuery()).entries.first {
            $0.id == conversation
        })
        XCTAssertNil(entry.avatar)
        XCTAssertNil(try rig.party.messages.snapshot(conversationID: conversation).peerAvatar)
        XCTAssertNil(try rig.groups.info(conversationID: conversation, localAci: rig.party.aci).avatar)
    }

    // MARK: - AC2: a rename from iOS keeps the photo

    /// A regression PIN, green before MSGR-6.16-IOS too (`plan` already carried the id through every re-seal): the
    /// PATCHed state, opened with the group key, still names the photo, and the stored bytes are untouched.
    func testARenameAfterTheRefreshKeepsThePhoto() async throws {
        let rig = try makeRig()
        try rig.serve(state: rig.vector.stateWithAvatar)
        rig.serveBlob(RouteResponse(status: 200, body: rig.vector.blob))
        try await rig.refreshAndSettle()
        rig.party.server.on("PATCH /v1/groups/\(rig.groupID)", .json(200, #"{"revision":3}"#))

        let renamed = try await rig.manager.update(groupID: rig.groupID, GroupChange(name: "Tenants Union West"))

        XCTAssertEqual(renamed.avatarAttachmentId, rig.vector.attachmentId)
        let patch = try XCTUnwrap(rig.party.server.requests("PATCH /v1/groups/\(rig.groupID)").last?.httpBody)
        let request = try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: patch)
        let state = try GroupStateCipher.open(XCTUnwrap(request.stateCiphertext), key: rig.vector.groupKey)
        XCTAssertEqual(state.name, "Tenants Union West")
        XCTAssertEqual(state.avatarAttachmentId, rig.vector.attachmentId, "the rename dropped the photo")
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg)
        XCTAssertEqual(try rig.groups.group(id: rig.groupID)?.avatarAttachmentId, rig.vector.attachmentId)
    }

    /// A stored record that never refreshed since the photo landed still carries the stored id through a rename.
    func testARenameOfAStoredGroupKeepsItsPhotoId() async throws {
        let rig = try makeRig(storedAvatarId: loadedId)
        try rig.groups.setAvatar(groupID: rig.groupID, jpeg: rig.vector.jpeg, attachmentId: loadedId)
        rig.party.server.on("PATCH /v1/groups/\(rig.groupID)", .json(200, #"{"revision":2}"#))

        try await rig.manager.update(groupID: rig.groupID, GroupChange(name: "Renamed"))

        let patch = try XCTUnwrap(rig.party.server.requests("PATCH /v1/groups/\(rig.groupID)").last?.httpBody)
        let request = try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: patch)
        let state = try GroupStateCipher.open(XCTUnwrap(request.stateCiphertext), key: rig.vector.groupKey)
        XCTAssertEqual(state.avatarAttachmentId, loadedId)
        XCTAssertEqual(try rig.groups.avatar(groupID: rig.groupID)?.jpeg, rig.vector.jpeg, "a rename cleared the photo")
    }

    /// The vector's attachment id, for a group stored with its photo already loaded.
    private let loadedId = "6a3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61"
    /// An earlier photo's id, stored before the state named the vector's.
    static let previousId = "1d2c3b4a-0000-4000-8000-000000000001"
}
