import Foundation
import LibSignalClient
@testable import MsgrStorage
import XCTest

extension GroupStoreTests {
    func testAnOrdinaryMemberCannotReplaceTheKeyOrPoisonItsRevision() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        var original = record()
        original.members[2].role = .member
        try groups.save(original)
        try groups.setSenderKeyDistributed(groupID: groupID, true)
        let distribution = try XCTUnwrap(UUID(uuidString: groupID))
        _ = try SenderKeyDistributionMessage(
            from: ProtocolAddress(name: "alice", deviceId: 1),
            distributionId: distribution,
            store: party.store,
            context: NullContext()
        )
        let before = try groups.group(id: groupID)
        let planted = Data(repeating: 7, count: 32)
        let rejected = try messages.apply(
            .groupKey(groupID: groupID, key: planted, revision: 5),
            guid: "member-replacement", sourceAci: priya, sourceDeviceId: 1, receivedAt: 1
        )
        XCTAssertEqual(rejected, .ignored)
        XCTAssertTrue(try messages.isProcessed(guid: "member-replacement"))
        XCTAssertEqual(try groups.group(id: groupID), before)
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 1)

        let forwarded = try messages.apply(
            .groupKey(groupID: groupID, key: XCTUnwrap(original.key), revision: 999),
            guid: "member-forward", sourceAci: priya, sourceDeviceId: 1, receivedAt: 1
        )
        XCTAssertEqual(forwarded, .groupKeyApplied(groupID: groupID))
        XCTAssertEqual(try groups.group(id: groupID), before)
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 1)

        let rotated = try messages.apply(
            .groupKey(groupID: groupID, key: planted, revision: 5),
            guid: "admin-rotation", sourceAci: ines, sourceDeviceId: 1, receivedAt: 1
        )
        XCTAssertEqual(rotated, .groupKeyApplied(groupID: groupID))
        XCTAssertEqual(try groups.group(id: groupID)?.key, planted)
        XCTAssertEqual(try groups.group(id: groupID)?.revision, 5)
        XCTAssertFalse(try XCTUnwrap(groups.group(id: groupID)).senderKeyDistributed)
        XCTAssertEqual(try party.store.senderKeyCount(distributionId: distribution), 0)
    }

    func testAMemberCanSupplyTheInitialKeyWithoutAdvancingTheServerRevision() throws {
        let party = try Fixture.party(name: "alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let messages = MessageStore(database: party.database)
        var initial = record(key: nil)
        initial.members[2].role = .member
        try groups.save(initial)
        let key = Data(repeating: 7, count: 32)
        let outcome = try messages.apply(
            .groupKey(groupID: groupID, key: key, revision: 999),
            guid: "initial-forward", sourceAci: priya, sourceDeviceId: 1, receivedAt: 1
        )
        XCTAssertEqual(outcome, .groupKeyApplied(groupID: groupID))
        XCTAssertEqual(try groups.group(id: groupID)?.key, key)
        XCTAssertEqual(try groups.group(id: groupID)?.revision, 4)
    }
}
