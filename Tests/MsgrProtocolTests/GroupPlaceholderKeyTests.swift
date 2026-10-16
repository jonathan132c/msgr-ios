import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS review: a `groupKey` for a group this device does not know creates a placeholder (the sender's key at
/// the sender's revision, only the sender on the roster). Being added directly by an admin — no invite-link join — must
/// still end with the real admin's key: a placeholder takes the next key from anyone, and `refresh` keeps a key only
/// when the server's state opens under it.
final class GroupPlaceholderKeyTests: XCTestCase {
    private var directory: URL?
    private let admin = "8b0f5a7e-3c2d-4e61-9f8a-1d2c3b4a5e6f"
    private let stranger = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
    private let planted = Data(repeating: 0x66, count: 32)
    private let real = Data(repeating: 0x2B, count: 32)

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The stranger plants K1 at revision 99; the real admin's K2 at revision 3 still replaces it, the refresh
    /// (state sealed under K2) confirms it, and from then on a non-roster sender is ignored again.
    func testTheRealAdminsKeyReplacesAStrangersPlaceholderKey() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: alice.database)
        let manager = GroupManager(groups: groups, sender: alice.sender, client: alice.server.client)
        let groupID = UUID().uuidString.lowercased()
        let seeded = try apply(alice, groupID, planted, revision: 99, from: stranger)
        XCTAssertEqual(seeded, .groupKeyApplied(groupID: groupID))

        let outcome = try apply(alice, groupID, real, revision: 3, from: admin)

        XCTAssertEqual(outcome, .groupKeyApplied(groupID: groupID), "the placeholder blocked the real admin's key")
        XCTAssertEqual(try groups.group(id: groupID)?.key, real)
        XCTAssertEqual(try groups.group(id: groupID)?.revision, 3)

        try serveRoster(groupID, sealedUnder: real, on: alice)
        let refreshed = try await manager.refresh(groupID: groupID)
        XCTAssertEqual(refreshed.key, real)
        XCTAssertEqual(refreshed.name, "Tenants")
        XCTAssertTrue(refreshed.serverConfirmed, "a state that opened under the key did not confirm the group")

        let late = try apply(alice, groupID, planted, revision: 100, from: stranger)
        XCTAssertEqual(late, .ignored, "a confirmed group took a key from outside its roster")
        XCTAssertEqual(try groups.group(id: groupID)?.key, real)
    }

    /// The server's state does not open under the planted key: the refresh forgets it (and every sender key), the
    /// group stays unconfirmed, and the real admin's key still applies afterwards.
    func testARefreshForgetsAPlaceholderKeyTheServersStateDoesNotOpenUnder() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        let groups = GroupStore(database: alice.database)
        let manager = GroupManager(groups: groups, sender: alice.sender, client: alice.server.client)
        let groupID = UUID().uuidString.lowercased()
        _ = try apply(alice, groupID, planted, revision: 99, from: stranger)
        try serveRoster(groupID, sealedUnder: real, on: alice)

        let refreshed = try await manager.refresh(groupID: groupID)

        XCTAssertNil(refreshed.key, "the refresh kept a key the server's state does not open under")
        XCTAssertNil(try groups.group(id: groupID)?.key)
        XCTAssertFalse(refreshed.serverConfirmed)
        XCTAssertEqual(try apply(alice, groupID, real, revision: 3, from: admin), .groupKeyApplied(groupID: groupID))
        XCTAssertEqual(try groups.group(id: groupID)?.key, real)
    }

    private func apply(
        _ party: MessagingParty,
        _ groupID: String,
        _ key: Data,
        revision: Int,
        from sender: String
    ) throws -> IncomingApplyOutcome {
        try party.messages.apply(
            .groupKey(groupID: groupID, key: key, revision: revision),
            guid: UUID().uuidString.lowercased(),
            sourceAci: sender,
            sourceDeviceId: 1,
            receivedAt: 1
        )
    }

    /// `GET /groups/{id}` answers the admin and Alice, the state sealed under `key`.
    private func serveRoster(_ groupID: String, sealedUnder key: Data, on party: MessagingParty) throws {
        let served = try GroupResponse(
            id: groupID,
            revision: 3,
            members: [GroupMemberWire(aci: admin, role: "admin"), GroupMemberWire(aci: party.aci, role: "member")],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: GroupStateCipher.seal(GroupState(name: "Tenants", description: ""), key: key),
            inviteLinkApproval: false
        )
        try party.server.on(
            "GET /v1/groups/\(groupID)",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
        )
    }
}
