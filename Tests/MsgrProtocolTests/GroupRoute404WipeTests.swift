import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.15-IOS AC3 through the production `GroupManager`: a 404 from a group route (GET, PATCH, the invite link)
/// for a group this device holds wipes it through the ONE wipe — group, conversation, message, sender keys gone and the
/// message's notifications handed to the seam — while a 403, a network error, or a 404 for a group it does not hold
/// deletes nothing.
final class GroupRoute404WipeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func setUp() async throws -> (GroupDisbandFixture, GroupManager) {
        let fixture = try await GroupDisbandFixture(in: XCTUnwrap(directory))
        let manager = GroupManager(
            groups: fixture.groups,
            sender: fixture.bob.sender,
            client: fixture.bob.server.client,
            wiper: fixture.wiper
        )
        let distribution = try XCTUnwrap(UUID(uuidString: GroupDisbandFixture.groupID)).uuidString
        try await fixture.bob.database.queue.write { db in
            try db.execute(
                sql: "INSERT INTO sender_keys (sender, device_id, distribution_id, record) VALUES (?, 1, ?, ?)",
                arguments: [fixture.alice.aci, distribution, Data([1])]
            )
        }
        return (fixture, manager)
    }

    private func assertWiped(
        _ fixture: GroupDisbandFixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        XCTAssertNil(try fixture.groups.group(id: GroupDisbandFixture.groupID), file: file, line: line)
        XCTAssertEqual(try fixture.count("SELECT COUNT(*) FROM conversations"), 0, file: file, line: line)
        XCTAssertEqual(
            try fixture.count("SELECT COUNT(*) FROM messages"), 0, "a system row remains", file: file, line: line
        )
        XCTAssertEqual(try fixture.count("SELECT COUNT(*) FROM sender_keys"), 0, file: file, line: line)
        let cancelled = await fixture.notifications.cancelled
        XCTAssertEqual(cancelled, [[fixture.groupMessage]], file: file, line: line)
    }

    func testAGet404WipesTheHeldGroup() async throws {
        let (fixture, manager) = try await setUp()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(404, "{}"))

        do {
            _ = try await manager.refresh(groupID: GroupDisbandFixture.groupID)
            XCTFail("a 404 refresh succeeded")
        } catch {
            XCTAssertEqual(error, .notFound)
        }

        try await assertWiped(fixture)
    }

    func testAPatch404WipesTheHeldGroup() async throws {
        let (fixture, manager) = try await setUp()
        fixture.bob.server.on("PATCH /v1/groups/\(GroupDisbandFixture.groupID)", .json(404, "{}"))

        _ = try? await manager.update(groupID: GroupDisbandFixture.groupID, GroupChange(name: "Renamed"))

        try await assertWiped(fixture)
    }

    func testAnInviteLink404WipesTheHeldGroup() async throws {
        let (fixture, manager) = try await setUp()
        fixture.bob.server.on("POST /v1/groups/\(GroupDisbandFixture.groupID)/invite-link", .json(404, "{}"))

        _ = try? await manager.setInviteLink(groupID: GroupDisbandFixture.groupID, enabled: true)

        try await assertWiped(fixture)
    }

    func testA403OrANetworkErrorDeletesNothing() async throws {
        let (fixture, manager) = try await setUp()
        fixture.bob.server.on(GroupDisbandFixture.groupRoute, .json(403, "{}"), .transportFailure, .json(500, "{}"))

        for _ in 0 ..< 3 {
            _ = try? await manager.refresh(groupID: GroupDisbandFixture.groupID)
        }

        XCTAssertEqual(fixture.bob.server.requests(GroupDisbandFixture.groupRoute).count, 3)
        try fixture.assertGroupKept()
        XCTAssertEqual(try fixture.count("SELECT COUNT(*) FROM sender_keys"), 1)
        let cancelled = await fixture.notifications.cancelled
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testA404ForAGroupThisDeviceDoesNotHoldWritesNoTombstone() async throws {
        let (fixture, _) = try await setUp()
        let stranger = UUID().uuidString.lowercased()

        let wiped = await fixture.wiper.routeFailed(.http(status: 404, body: Data()), groupID: stranger)

        XCTAssertFalse(wiped)
        XCTAssertFalse(try fixture.bob.messages.isGroupWiped(stranger))
        try fixture.assertGroupKept()
    }
}
