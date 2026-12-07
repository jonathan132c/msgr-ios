import Foundation
import GRDB
import LibSignalClient
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: GroupStore over a real encrypted temp database — the group conversation, stable member handles, the
/// info snapshot (no aci, "You" first), key rotation clearing every sender key, and the incoming group writes
/// `MessageStore.apply` makes (group texts with sender names, the `groupKey` acceptance rules).
final class GroupStoreTests: XCTestCase {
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

    func record(key: Data? = Data(repeating: 1, count: 32)) -> GroupRecord {
        GroupRecord(
            id: groupID.uppercased(),
            key: key,
            revision: 4,
            name: "Tenants Union",
            description: "Building updates and meeting notes",
            timerSeconds: 2_419_200,
            permissions: GroupPermissions(
                addMembers: .members,
                sendMessages: .members,
                editInfo: .admins,
                pinMessages: .admins
            ),
            inviteLinkApproval: true,
            members: [
                GroupMember(aci: ines, role: .admin, displayName: "Ines Vidal", label: "Treasurer"),
                GroupMember(aci: own, role: .admin, label: "Floor 3 rep"),
                GroupMember(aci: priya, role: .pending, displayName: "Priya Nair"),
            ]
        )
    }

    func testSaveCreatesTheGroupConversationAndRoundTrips() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)

        let conversationID = try groups.save(record())

        let stored = try XCTUnwrap(groups.group(id: groupID))
        XCTAssertEqual(stored, record())
        XCTAssertEqual(try groups.group(conversationID: conversationID), stored)
        let snapshot = try MessageStore(database: party.database).snapshot(conversationID: conversationID)
        XCTAssertTrue(snapshot.isGroup)
        XCTAssertEqual(snapshot.title, "Tenants Union")
        XCTAssertEqual(snapshot.timerSeconds, 2_419_200)
        XCTAssertEqual(try groups.save(record()), conversationID, "a second save made a second conversation")
    }

    func testTheInfoSnapshotPutsYouFirstCarriesNoAciAndKeepsMemberHandles() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let conversationID = try groups.save(record())

        let info = try groups.info(conversationID: conversationID, localAci: own.uppercased())
        XCTAssertEqual(info.members.map(\.name), [nil, "Ines Vidal", "Priya Nair"])
        XCTAssertEqual(info.members.map(\.isSelf), [true, false, false])
        XCTAssertEqual(info.members.map(\.label), ["Floor 3 rep", "Treasurer", nil])
        XCTAssertEqual(info.members.map(\.role), [.admin, .admin, .pending])
        XCTAssertFalse(info.members.contains { [own, ines, priya].contains($0.memberID) }, "an aci reached the screen")
        let priyaHandle = try XCTUnwrap(info.members.last?.memberID)
        XCTAssertEqual(try groups.aci(memberID: priyaHandle), priya)

        var approved = record()
        approved.members[2].role = .member
        try groups.save(approved)
        let after = try groups.info(conversationID: conversationID, localAci: own)
        XCTAssertEqual(after.members.last?.memberID, priyaHandle, "a re-save changed the member's handle")
        XCTAssertEqual(after.members.last?.name, "Priya Nair", "a re-save dropped the display name")
    }

    func testRotatingTheKeyForgetsEverySenderKeyOfTheGroupOnly() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        try groups.save(record())
        let distribution = try XCTUnwrap(UUID(uuidString: groupID))
        let other = UUID()
        for (sender, id) in [("alice", distribution), ("ines", distribution), ("ines", other)] {
            let address = try ProtocolAddress(name: sender, deviceId: 1)
            _ = try SenderKeyDistributionMessage(
                from: address,
                distributionId: id,
                store: party.store,
                context: NullContext()
            )
        }
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 2)

        try groups.setSenderKeyDistributed(groupID: groupID, true)
        try groups.rotateKey(groupID: groupID, key: Data(repeating: 9, count: 32), revision: 5)

        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 0)
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: other), 1, "another group's key was cleared")
        let stored = try XCTUnwrap(groups.group(id: groupID))
        XCTAssertEqual(stored.key, Data(repeating: 9, count: 32))
        XCTAssertEqual(stored.revision, 5)
        XCTAssertFalse(stored.senderKeyDistributed)

        _ = try SenderKeyDistributionMessage(
            from: ProtocolAddress(name: "alice", deviceId: 1),
            distributionId: distribution,
            store: party.store,
            context: NullContext()
        )
        try party.store.clearSenderKeys(distributionId: distribution)
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 0)
    }

    /// MSGR-6.10-IOS: the sender is named through the production contact-name writer, not the roster display name
    /// production never writes; the bubble reads what Group info reads for her.
    func testAGroupTextLandsInTheGroupWithTheSendersName() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        var unnamed = record()
        unnamed.members[0].displayName = nil
        let conversationID = try groups.save(unnamed)
        try PeerProfileStore(database: party.database).rememberContactName(aci: ines, name: "Ines Vidal")

        let outcome = try messages.apply(
            .groupText(groupID: groupID, timestamp: 10, body: "Meeting at 7", quote: nil, expireTimerSeconds: nil),
            guid: "g1",
            sourceAci: ines,
            sourceDeviceId: 1,
            receivedAt: 11
        )
        XCTAssertEqual(
            outcome,
            try .storedText(messageID: XCTUnwrap(outcome.messageID), conversationID: conversationID)
        )
        try groups.insertSystemRow(groupID: groupID, text: "You changed the group name", timestamp: 14)

        let snapshot = try messages.snapshot(conversationID: conversationID)
        XCTAssertEqual(snapshot.messages.map(\.body), ["Meeting at 7", "You changed the group name"])
        XCTAssertEqual(snapshot.messages.map(\.senderName), ["Ines Vidal", nil])
        XCTAssertEqual(snapshot.messages.first?.senderName, try groups.memberName(groupID: groupID, aci: ines))
        XCTAssertEqual(snapshot.messages.last?.kind, .system)
        XCTAssertNil(snapshot.messages.last?.systemType, "a group system row needs no new system_type")
    }

    /// A known group's transcript takes texts only from its active roster: a stranger or a pending joiner is
    /// ignored (only the guid is recorded), so nothing can be attributed to a group its sender is not in.
    func testAGroupTextFromOutsideTheActiveRosterIsIgnored() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        let conversationID = try groups.save(record())

        for (guid, sender) in [("s1", UUID().uuidString.lowercased()), ("s2", priya)] {
            let outcome = try messages.apply(
                .groupText(groupID: groupID, timestamp: 12, body: "hi", quote: nil, expireTimerSeconds: nil),
                guid: guid,
                sourceAci: sender,
                sourceDeviceId: 1,
                receivedAt: 13
            )
            XCTAssertEqual(outcome, .ignored, "a text from outside the active roster was stored")
            XCTAssertTrue(try messages.isProcessed(guid: guid), "the ignored envelope's guid was not recorded")
        }
        XCTAssertTrue(try messages.snapshot(conversationID: conversationID).messages.isEmpty)
    }

    func testAGroupKeyIsAcceptedOnlyFromAnActiveMemberAndNeverBackwards() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        try groups.save(record())
        let newKey = Data(repeating: 7, count: 32)

        let fromPending = try messages.apply(
            .groupKey(groupID: groupID, key: newKey, revision: 9),
            guid: "k1",
            sourceAci: priya,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        XCTAssertEqual(fromPending, .ignored, "a pending joiner replaced the key")
        let stale = try messages.apply(
            .groupKey(groupID: groupID, key: newKey, revision: 3),
            guid: "k2",
            sourceAci: ines,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        XCTAssertEqual(stale, .ignored, "an older revision replaced the key")
        let fromStranger = try messages.apply(
            .groupKey(groupID: groupID, key: newKey, revision: 9),
            guid: "k2s",
            sourceAci: UUID().uuidString.lowercased(),
            sourceDeviceId: 1,
            receivedAt: 1
        )
        XCTAssertEqual(fromStranger, .ignored, "a sender outside the roster replaced a confirmed group's key")
        XCTAssertEqual(try groups.group(id: groupID)?.key, Data(repeating: 1, count: 32))

        let rotated = try messages.apply(
            .groupKey(groupID: groupID, key: newKey, revision: 5),
            guid: "k3",
            sourceAci: ines,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        XCTAssertEqual(rotated, .groupKeyApplied(groupID: groupID))
        XCTAssertEqual(try groups.group(id: groupID)?.key, newKey)
        XCTAssertEqual(try groups.group(id: groupID)?.revision, 5)
    }

    func testAGroupKeyForAnUnknownGroupMakesAnUnconfirmedPlaceholder() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        let newKey = Data(repeating: 7, count: 32)
        let unknownGroup = UUID().uuidString.lowercased()
        let first = try messages.apply(
            .groupKey(groupID: unknownGroup, key: newKey, revision: 1),
            guid: "k4",
            sourceAci: ines,
            sourceDeviceId: 1,
            receivedAt: 1
        )
        XCTAssertEqual(first, .groupKeyApplied(groupID: unknownGroup))
        let placeholder = try XCTUnwrap(groups.group(id: unknownGroup))
        XCTAssertNil(placeholder.name)
        XCTAssertEqual(placeholder.role(of: ines), .member)
    }

    /// A stranger's `groupKey` (or group text) for an unknown group makes a placeholder holding only the stranger; the
    /// real admin — not on that roster, at a lower revision — must still replace the key, and every sender key the
    /// placeholder gathered is forgotten.
    func testAPlaceholderNeverBlocksTheRealAdminsKey() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        let stranger = UUID().uuidString.lowercased()
        let real = Data(repeating: 0x2B, count: 32)
        let seeds: [(String, (String) -> IncomingContent)] = [
            ("key", { .groupKey(groupID: $0, key: Data(repeating: 0x66, count: 32), revision: 99) }),
            ("text", { .groupText(groupID: $0, timestamp: 1, body: "hi", quote: nil, expireTimerSeconds: nil) }),
        ]
        for (seed, content) in seeds {
            let id = UUID().uuidString.lowercased()
            _ = try messages.apply(
                content(id),
                guid: "seed-\(seed)",
                sourceAci: stranger,
                sourceDeviceId: 1,
                receivedAt: 1
            )
            let distribution = try XCTUnwrap(UUID(uuidString: id))
            _ = try SenderKeyDistributionMessage(
                from: ProtocolAddress(name: stranger, deviceId: 1),
                distributionId: distribution,
                store: party.store,
                context: NullContext()
            )

            let outcome = try messages.apply(
                .groupKey(groupID: id, key: real, revision: 3),
                guid: "real-\(seed)",
                sourceAci: ines,
                sourceDeviceId: 1,
                receivedAt: 2
            )

            XCTAssertEqual(outcome, .groupKeyApplied(groupID: id), "a \(seed) placeholder blocked the admin's key")
            let stored = try XCTUnwrap(groups.group(id: id))
            XCTAssertEqual(stored.key, real, seed)
            XCTAssertEqual(stored.revision, 3, seed)
            XCTAssertFalse(stored.senderKeyDistributed, seed)
            XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 0, seed)
        }
    }
}

private extension IncomingApplyOutcome {
    var messageID: String? {
        if case let .storedText(id, _) = self {
            return id
        }
        return nil
    }
}
