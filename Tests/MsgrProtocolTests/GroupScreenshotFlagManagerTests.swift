import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC3 through the production `GroupManager` over a stub relay: an admin's change is ONE PATCH carrying
/// exactly `{"blockScreenshotters":true,"revision":n}` and is stored only after the relay's 2xx; a 403 is `.forbidden`
/// (the screen's "Only admins can change this") and stores nothing; a refresh stores the flag the relay returns and
/// leaves it alone when the relay returns none (a relay without MSGR-33.2-SERVER).
final class GroupScreenshotFlagManagerTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000cc"
    private static var route: String {
        "PATCH /v1/groups/\(groupID)"
    }

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// An admin's device holding the group at revision 1, with a manager over its stub relay.
    private struct Admin {
        let party: MessagingParty
        let groups: GroupStore
        let manager: GroupManager
    }

    private func admin() throws -> Admin {
        let party = try MessagingFixture.party("admin", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        try groups.save(
            GroupRecord(
                id: Self.groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants",
                members: [GroupMember(aci: party.aci, role: .admin)]
            )
        )
        let manager = GroupManager(groups: groups, sender: party.sender, client: party.server.client)
        return Admin(party: party, groups: groups, manager: manager)
    }

    func testAnAdminsChangeIsOnePatchWithOnlyTheFlagAndTheRevision() async throws {
        let rig = try admin()
        let (party, groups, manager) = (rig.party, rig.groups, rig.manager)
        party.server.on(Self.route, .json(200, #"{"revision":2}"#))

        let record = try await manager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: true))

        let requests = party.server.requests(Self.route)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(
            requests.first?.httpBody.flatMap { String(bytes: $0, encoding: .utf8) },
            #"{"blockScreenshotters":true,"revision":1}"#
        )
        XCTAssertTrue(record.blockScreenshotters)
        XCTAssertEqual(record.revision, 2)
        XCTAssertEqual(try groups.group(id: Self.groupID)?.blockScreenshotters, true)
    }

    func testA403IsForbiddenAndStoresNothing() async throws {
        let rig = try admin()
        let (party, groups, manager) = (rig.party, rig.groups, rig.manager)
        party.server.on(Self.route, .json(403, "{}"))

        do {
            _ = try await manager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: true))
            XCTFail("a 403 succeeded")
        } catch {
            XCTAssertEqual(error, .forbidden)
        }

        XCTAssertEqual(try groups.group(id: Self.groupID)?.blockScreenshotters, false, "a refused change was stored")
        XCTAssertEqual(try groups.group(id: Self.groupID)?.revision, 1)
    }

    func testARefreshStoresTheRelaysFlagAndAnAbsentOneLeavesItAlone() async throws {
        let rig = try admin()
        let (party, groups, manager) = (rig.party, rig.groups, rig.manager)
        func serve(flag: Bool?) throws {
            let response = GroupResponse(
                id: Self.groupID,
                revision: 3,
                members: [GroupMemberWire(aci: party.aci, role: "admin")],
                permissions: GroupManager.wire(.defaults),
                stateCiphertext: Data(repeating: 1, count: 40),
                inviteLinkApproval: false,
                blockScreenshotters: flag
            )
            try party.server.replace("GET /v1/groups/\(Self.groupID)", RouteResponse(
                status: 200, body: MsgrWire.makeEncoder().encode(response)
            ))
        }

        try serve(flag: true)
        _ = try await manager.refresh(groupID: Self.groupID)
        XCTAssertEqual(try groups.group(id: Self.groupID)?.blockScreenshotters, true)

        try serve(flag: nil)
        _ = try await manager.refresh(groupID: Self.groupID)
        XCTAssertEqual(
            try groups.group(id: Self.groupID)?.blockScreenshotters, true,
            "a relay that returns no field must leave the stored flag unchanged"
        )

        try serve(flag: false)
        _ = try await manager.refresh(groupID: Self.groupID)
        XCTAssertEqual(try groups.group(id: Self.groupID)?.blockScreenshotters, false)
    }
}
