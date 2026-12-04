import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS AC4 and the manager's other routes over one device's stub server: PATCH's 409 refetch-and-retry is
/// bounded to exactly one retry carrying the revision the 409 named; invite links and joins store what the server said.
final class GroupManagerTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let conflict = RouteResponse.json(
        409,
        #"{"error":{"code":"REVISION_MISMATCH","message":"the group changed since that revision","requestId":"r"},"#
            + #""revision":7}"#
    )

    /// AC4: 409 {revision: 7} then 200 — exactly two PATCHes, the second carrying revision 7.
    func testAConflictRetriesExactlyOnceWithTheRevisionTheServerNamed() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        fixture.party.server.on(fixture.patch, Self.conflict, .json(200, #"{"revision":8}"#))

        let updated = try await fixture.manager.update(groupID: fixture.id, GroupChange(name: "Tenants Union West"))

        let bodies = try fixture.patchBodies()
        XCTAssertEqual(bodies.map(\.revision), [5, 7], "the retry did not carry the 409's revision")
        XCTAssertEqual(updated.revision, 8)
        XCTAssertEqual(try fixture.groups.group(id: fixture.id)?.name, "Tenants Union West")
        XCTAssertEqual(
            try GroupStateCipher.open(XCTUnwrap(bodies.last?.stateCiphertext), key: Fixture.key).name,
            "Tenants Union West"
        )
        let rows = try fixture.messages.snapshot(conversationID: fixture.conversationID).messages.compactMap(\.body)
        XCTAssertEqual(rows, ["You changed the group name"])
    }

    /// AC4: a second 409 gives up with the typed, visible `.revisionConflict` after exactly two PATCHes; nothing local
    /// changes.
    func testASecondConflictGivesUpAfterExactlyTwoAttempts() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        fixture.party.server.on(fixture.patch, Self.conflict)

        do {
            try await fixture.manager.update(groupID: fixture.id, GroupChange(name: "Renamed"))
            XCTFail("a second 409 did not fail")
        } catch {
            XCTAssertEqual(error, .revisionConflict)
        }
        XCTAssertEqual(try fixture.patchBodies().map(\.revision), [5, 7], "not exactly one retry")
        XCTAssertEqual(try fixture.groups.group(id: fixture.id)?.name, "Tenants Union")
        XCTAssertEqual(try fixture.groups.group(id: fixture.id)?.revision, 5)
    }

    /// The retry re-plans on the refetched copy: GET /groups/{id} after the 409 replaces the roster first.
    func testTheRetryReplansOnTheRefetchedRoster() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        let newcomer = UUID().uuidString.lowercased()
        let state = try GroupStateCipher.seal(GroupState(name: "Tenants Union", description: ""), key: Fixture.key)
        let served = GroupResponse(
            id: fixture.id,
            revision: 7,
            members: [
                GroupMemberWire(aci: fixture.party.aci, role: "admin"),
                GroupMemberWire(aci: Fixture.bob, role: "member"),
                GroupMemberWire(aci: newcomer, role: "pending"),
            ],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: state,
            inviteLinkApproval: true
        )
        try fixture.party.server.on(
            "GET /v1/groups/\(fixture.id)",
            RouteResponse(status: 200, body: MsgrWire.makeEncoder().encode(served))
        )
        fixture.party.server.on(fixture.patch, Self.conflict, .json(200, #"{"revision":8}"#))

        try await fixture.manager.update(groupID: fixture.id, GroupChange(removeMembers: [newcomer]))

        let bodies = try fixture.patchBodies()
        XCTAssertNil(bodies.first?.members, "the first plan knew no pending joiner to reject")
        XCTAssertEqual(bodies.last?.members?.map(\.aci), [fixture.party.aci, Fixture.bob])
        XCTAssertNil(bodies.last?.stateCiphertext, "rejecting a pending joiner rotated the key")
    }

    func testInviteLinkOnStoresTheMintedIdAndOffRevokesIt() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        let route = "POST /v1/groups/\(fixture.id)/invite-link"
        fixture.party.server.on(
            route,
            .json(200, #"{"linkId":"0123456789ABCDEF0123456789abcdef"}"#),
            .json(200, #"{"linkId":"ffffffffffffffffffffffffffffffff"}"#)
        )

        let link = try await fixture.manager.setInviteLink(groupID: fixture.id, enabled: true)
        XCTAssertEqual(link, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(try fixture.groups.group(id: fixture.id)?.inviteLinkId, link)

        let off = try await fixture.manager.setInviteLink(groupID: fixture.id, enabled: false)
        XCTAssertNil(off)
        XCTAssertNil(try fixture.groups.group(id: fixture.id)?.inviteLinkId)
        XCTAssertEqual(fixture.party.server.requests(route).count, 2, "turning the link off did not replace it")
    }

    func testJoiningAnApprovalLinkStoresAPendingGroup() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        let other = UUID().uuidString.lowercased()
        let link = "abcdefabcdefabcdefabcdefabcdefab"
        fixture.party.server.on(
            "POST /v1/groups/join/\(link)",
            .json(200, #"{"id":"\#(other)","role":"pending","revision":3}"#)
        )

        let outcome = try await fixture.manager.join(linkId: link)

        XCTAssertTrue(outcome.isPending)
        XCTAssertEqual(outcome.groupID, other)
        let stored = try XCTUnwrap(fixture.groups.group(id: other))
        XCTAssertEqual(stored.membership, .pending)
        XCTAssertNil(stored.key, "a pending joiner holds no key")
        XCTAssertEqual(stored.role(of: fixture.party.aci), .pending)
    }

    func testAnUnknownLinkIsNotFound() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        let link = "00000000000000000000000000000000"
        fixture.party.server.on(
            "POST /v1/groups/join/\(link)",
            .json(404, #"{"error":{"code":"NOT_FOUND","message":"no such invite link","requestId":"r"}}"#)
        )
        do {
            _ = try await fixture.manager.join(linkId: link)
            XCTFail("an unknown link joined")
        } catch {
            XCTAssertEqual(error, .notFound)
        }
    }

    /// MSGR-31.12-IOS AC4: a 410 from the join lookup is the typed `.inviteExpired` (the camera's group preview says
    /// the invite has expired), never the generic `.network`; exactly one request, nothing stored.
    func testAGoneLinkIsInviteExpired() async throws {
        let fixture = try Fixture(in: XCTUnwrap(directory))
        let link = "11111111111111111111111111111111"
        let route = "POST /v1/groups/join/\(link)"
        fixture.party.server.on(
            route,
            .json(410, #"{"error":{"code":"GONE","message":"invite link expired","requestId":"r"}}"#)
        )
        do {
            _ = try await fixture.manager.join(linkId: link)
            XCTFail("an expired link joined")
        } catch {
            XCTAssertEqual(error, .inviteExpired)
        }
        XCTAssertEqual(fixture.party.server.requests(route).count, 1)
    }

    /// One device with a stored group at revision 5: itself admin, Bob a member.
    private struct Fixture {
        static let key = Data(repeating: 0x2A, count: 32)
        static let bob = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

        let party: MessagingParty
        let groups: GroupStore
        let messages: MessageStore
        let manager: GroupManager
        let id = UUID().uuidString.lowercased()
        let conversationID: String

        var patch: String {
            "PATCH /v1/groups/\(id)"
        }

        init(in root: URL) throws {
            party = try MessagingFixture.party("alice", in: root)
            groups = GroupStore(database: party.database)
            messages = MessageStore(database: party.database)
            manager = GroupManager(groups: groups, sender: party.sender, client: party.server.client)
            conversationID = try groups.save(
                GroupRecord(
                    id: id,
                    key: Self.key,
                    revision: 5,
                    name: "Tenants Union",
                    members: [GroupMember(aci: party.aci, role: .admin), GroupMember(aci: Self.bob, role: .member)]
                )
            )
        }

        func patchBodies() throws -> [GroupPatchRequest] {
            try party.server.requests(patch).map { request in
                try MsgrWire.makeDecoder().decode(GroupPatchRequest.self, from: XCTUnwrap(request.httpBody))
            }
        }
    }
}
