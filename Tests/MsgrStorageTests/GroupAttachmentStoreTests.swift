import Foundation
@testable import MsgrStorage
import XCTest

/// MSGR-6.12-IOS: `MessageStore.apply(.groupAttachment)` over a real encrypted temp database. Storage re-derives both
/// authorizations itself: the document must name the envelope's group, and a known group admits only its active
/// roster (the group text rule). An admitted one is an incoming row with `pending` files in the group conversation;
/// everything refused records only its guid.
final class GroupAttachmentStoreTests: XCTestCase {
    var directory: URL?
    let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
    let own = "00000000-0000-4000-8000-000000000001"
    let ines = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"
    let priya = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func record() -> GroupRecord {
        GroupRecord(
            id: groupID,
            key: Data(repeating: 1, count: 32),
            revision: 4,
            name: "Tenants Union",
            members: [
                GroupMember(aci: ines, role: .admin),
                GroupMember(aci: own, role: .member),
                GroupMember(aci: priya, role: .pending),
            ]
        )
    }

    private func file() -> NewAttachment {
        NewAttachment(
            remoteID: "0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35",
            contentType: "image/jpeg",
            fileName: nil,
            size: 412_337,
            durationMs: nil,
            width: 2048,
            height: 1536,
            viewOnce: false,
            digest: Data(repeating: 0x22, count: 32),
            transportKey: Data(repeating: 0x11, count: 32),
            transportNonce: Data(repeating: 0x33, count: 12),
            state: .pending
        )
    }

    /// The stored attachment's message id, failing the test for any other outcome.
    private func storedID(_ outcome: IncomingApplyOutcome) throws -> String {
        guard case let .storedAttachment(messageID, _) = outcome else {
            XCTFail("not stored as an attachment: \(outcome)")
            throw MsgrStorageError.writeFailed
        }
        return messageID
    }

    private func content(documentGroupID: String?) -> IncomingContent {
        .groupAttachment(
            groupID: groupID,
            documentGroupID: documentGroupID,
            timestamp: 10,
            body: "Floor plan",
            attachments: [file()],
            expireTimerSeconds: nil
        )
    }

    func testAnActiveMembersAttachmentIsAPendingRowInTheGroupConversation() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        let conversationID = try groups.save(record())

        let outcome = try messages.apply(
            content(documentGroupID: groupID.uppercased()), guid: "a1", sourceAci: ines, sourceDeviceId: 1,
            receivedAt: 11
        )

        let messageID = try storedID(outcome)
        XCTAssertEqual(outcome, .storedAttachment(messageID: messageID, conversationID: conversationID))
        let snapshot = try messages.snapshot(conversationID: conversationID)
        let entry = try ConversationStore(database: party.database).snapshot(ChatListQuery()).entries
            .first { $0.id == conversationID }
        XCTAssertEqual(entry?.unreadCount, 1)
        let row = try XCTUnwrap(snapshot.messages.first)
        XCTAssertEqual(snapshot.messages.count, 1)
        XCTAssertEqual(row.direction, .incoming)
        XCTAssertEqual(row.body, "Floor plan")
        XCTAssertEqual(row.attachments.map(\.state), [.pending])
        XCTAssertNotNil(row.senderName, "a group attachment bubble is named like a group text's")
        let stored = try XCTUnwrap(messages.attachments(messageID: messageID).first)
        XCTAssertEqual(stored.transportKey, Data(repeating: 0x11, count: 32), "the download needs the transport key")

        let again = try messages.apply(
            content(documentGroupID: groupID), guid: "a1", sourceAci: ines, sourceDeviceId: 1, receivedAt: 12
        )
        XCTAssertEqual(again, .duplicate)
        XCTAssertEqual(try messages.snapshot(conversationID: conversationID).messages.count, 1)
    }

    /// AC3: a stranger, a pending joiner, a document naming another group and one naming none write no row; every
    /// guid is still recorded, so a redelivery is a duplicate.
    func testNonMembersAndOtherOrMissingGroupsWriteNoRow() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        let conversationID = try groups.save(record())
        let other = UUID().uuidString.lowercased()
        struct Case {
            let guid: String
            let sender: String
            let documentGroupID: String?
        }
        let cases = [
            Case(guid: "stranger", sender: UUID().uuidString.lowercased(), documentGroupID: groupID),
            Case(guid: "pending", sender: priya, documentGroupID: groupID),
            Case(guid: "other-group", sender: ines, documentGroupID: other),
            Case(guid: "no-group", sender: ines, documentGroupID: nil),
        ]
        for item in cases {
            let outcome = try messages.apply(
                content(documentGroupID: item.documentGroupID), guid: item.guid, sourceAci: item.sender,
                sourceDeviceId: 1, receivedAt: 13
            )
            XCTAssertEqual(outcome, .ignored, item.guid)
            XCTAssertTrue(try messages.isProcessed(guid: item.guid), "\(item.guid): the guid was not recorded")
        }
        XCTAssertEqual(try messages.snapshot(conversationID: conversationID).messages, [])
        XCTAssertNil(try groups.group(id: other), "the group the document named was created")
    }

    /// The unknown-group decision, made visible: like a group text from a group this device does not hold yet, the
    /// attachment opens an untitled, unconfirmed placeholder holding only its sender (whose key the real admin's
    /// `groupKey` still replaces) — and only when the document names that same group.
    func testAnUnknownGroupsAttachmentOpensAPlaceholderLikeAGroupText() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)

        let outcome = try messages.apply(
            content(documentGroupID: groupID), guid: "u1", sourceAci: ines, sourceDeviceId: 1, receivedAt: 1
        )

        let placeholder = try XCTUnwrap(groups.group(id: groupID))
        XCTAssertFalse(placeholder.serverConfirmed)
        XCTAssertNil(placeholder.key)
        XCTAssertEqual(placeholder.members.map(\.aci), [ines])
        let conversationID = try XCTUnwrap(groups.conversationID(groupID: groupID))
        let messageID = try storedID(outcome)
        XCTAssertEqual(outcome, .storedAttachment(messageID: messageID, conversationID: conversationID))
    }
}
