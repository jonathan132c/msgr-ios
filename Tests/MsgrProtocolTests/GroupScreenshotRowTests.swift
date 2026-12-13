import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS AC2 / AC3(b) through the production `GroupManager` over a stub relay: a fetched group whose
/// `blockScreenshotters` CHANGES adds one system row to the group's conversation; the same value again adds nothing;
/// the admin who made the change sees "You required …" and not the group form — on the device that sent the PATCH and,
/// as the group's only admin, on its other devices through the fetch; a placeholder, an unstored group and a relay
/// without the field establish a baseline silently. The group-form cases run as a member (another account is admin).
final class GroupScreenshotRowTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000dd"
    private static let required = "Screenshot blocking is now required in this group"
    private static let released = "Screenshot blocking is no longer required in this group"
    private static let otherAdmin = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Rig {
        let party: MessagingParty
        let groups: GroupStore
        let manager: GroupManager
        let soleAdmin: Bool

        /// This account as the only admin (`soleAdmin`), or as a member beside another admin.
        var roster: [GroupMember] {
            soleAdmin
                ? [GroupMember(aci: party.aci, role: .admin)]
                : [
                    GroupMember(aci: GroupScreenshotRowTests.otherAdmin, role: .admin),
                    GroupMember(aci: party.aci, role: .member),
                ]
        }
    }

    private func rig(stored: Bool = true, confirmed: Bool = true, soleAdmin: Bool = false) throws -> Rig {
        let party = try MessagingFixture.party("admin", in: XCTUnwrap(directory))
        let groups = GroupStore(database: party.database)
        let manager = GroupManager(groups: groups, sender: party.sender, client: party.server.client)
        let rig = Rig(party: party, groups: groups, manager: manager, soleAdmin: soleAdmin)
        if stored {
            try groups.save(
                GroupRecord(
                    id: Self.groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants",
                    members: rig.roster, serverConfirmed: confirmed
                )
            )
        }
        return rig
    }

    private func serve(_ rig: Rig, flag: Bool?, revision: Int = 3) throws {
        let response = GroupResponse(
            id: Self.groupID,
            revision: revision,
            members: rig.roster.map(GroupManager.wire),
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: Data(repeating: 1, count: 40),
            inviteLinkApproval: false,
            blockScreenshotters: flag
        )
        try rig.party.server.replace("GET /v1/groups/\(Self.groupID)", RouteResponse(
            status: 200, body: MsgrWire.makeEncoder().encode(response)
        ))
    }

    private func refresh(_ rig: Rig, flag: Bool?, revision: Int = 3) async throws {
        try serve(rig, flag: flag, revision: revision)
        _ = try await rig.manager.refresh(groupID: Self.groupID)
    }

    /// The group conversation's system rows that mention screenshot blocking, oldest first.
    private func rows(_ rig: Rig) throws -> [String] {
        try rig.party.database.queue.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT m.body FROM messages m JOIN groups g ON g.conversation_id = m.conversation_id
                WHERE g.id = ? AND m.kind = 'system' AND m.system_type IS NULL AND m.body LIKE '%creenshot blocking%'
                ORDER BY m.timestamp, m.rowid
                """,
                arguments: [Self.groupID]
            )
        }
    }

    /// The required row's kind, direction, system type and sender (synchronous, so GRDB's blocking read is used).
    private func requiredRowFields(_ rig: Rig) throws -> [String?]? {
        try rig.party.database.queue.read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT kind, direction, system_type, sender_aci FROM messages WHERE body = ?",
                arguments: [Self.required]
            ).map { [$0["kind"], $0["direction"], $0["system_type"], $0["sender_aci"]] }
        }
    }

    func testAFetchGoingFalseToTrueAddsTheRequiredRowOnce() async throws {
        let rig = try rig()

        try await refresh(rig, flag: true)

        XCTAssertEqual(try rows(rig), [Self.required])
    }

    func testTheSameValueAgainAddsNothingMore() async throws {
        let rig = try rig()
        try await refresh(rig, flag: true)

        try await refresh(rig, flag: true, revision: 4)
        try await refresh(rig, flag: true, revision: 5)

        XCTAssertEqual(try rows(rig), [Self.required])
    }

    func testALaterFetchGoingTrueToFalseAddsTheNoLongerRequiredRow() async throws {
        let rig = try rig()
        try await refresh(rig, flag: true)

        try await refresh(rig, flag: false, revision: 4)

        XCTAssertEqual(try rows(rig), [Self.required, Self.released])
    }

    func testAnUnchangedFalseAddsNothing() async throws {
        let rig = try rig()

        try await refresh(rig, flag: false)

        XCTAssertEqual(try rows(rig), [])
    }

    func testARelayWithoutTheFieldNeverAddsARow() async throws {
        let rig = try rig()
        try await refresh(rig, flag: true)

        try await refresh(rig, flag: nil, revision: 4)

        XCTAssertEqual(try rows(rig), [Self.required])
        XCTAssertEqual(try rig.groups.group(id: Self.groupID)?.blockScreenshotters, true)
    }

    func testAnUnconfirmedPlaceholderEstablishesItsBaselineSilently() async throws {
        let rig = try rig(confirmed: false)

        try await refresh(rig, flag: true)

        XCTAssertEqual(try rows(rig), [], "a placeholder's first fetch is a baseline, not a change")
        XCTAssertEqual(try rig.groups.group(id: Self.groupID)?.blockScreenshotters, true)
    }

    func testAnUnstoredGroupsFirstFetchWritesNoRow() async throws {
        let rig = try rig(stored: false)

        try await refresh(rig, flag: true)

        XCTAssertEqual(try rows(rig), [])
        XCTAssertEqual(try rig.groups.group(id: Self.groupID)?.blockScreenshotters, true)
    }

    func testTheRowIsAnUntypedIncomingSystemRowAtTheClock() async throws {
        let rig = try rig()

        try await refresh(rig, flag: true)

        let row = try XCTUnwrap(requiredRowFields(rig))
        XCTAssertEqual(row[0], "system")
        XCTAssertEqual(row[1], "incoming")
        XCTAssertNil(row[2], "an untyped row is never announced")
        XCTAssertNil(row[3], "the row names no member")
    }

    /// AC3(b): the admin's own change reads "You required …"; the refresh that follows finds no difference.
    func testTheAdminWhoChangedItSeesTheYouRowAndNotTheGroupRow() async throws {
        let rig = try rig(soleAdmin: true)
        rig.party.server.on("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":2}"#))

        _ = try await rig.manager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: true))
        try await refresh(rig, flag: true, revision: 2)

        XCTAssertEqual(try rows(rig), ["You required screenshot blocking"])
        XCTAssertEqual(try rows(rig).filter { $0.contains("in this group") }, [])
    }

    func testTheAdminTurningItOffSeesTheYouStoppedRow() async throws {
        let rig = try rig(soleAdmin: true)
        rig.party.server.on("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":2}"#))
        _ = try await rig.manager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: true))
        rig.party.server.replace("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":3}"#))

        _ = try await rig.manager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: false))
        try await refresh(rig, flag: false, revision: 3)

        XCTAssertEqual(
            try rows(rig),
            ["You required screenshot blocking", "You stopped requiring screenshot blocking"]
        )
    }

    /// AC3(b) on the admin's OTHER device: it sent no PATCH, so it learns the change only through the fetch; as the
    /// group's only admin nobody else can have made it, so it shows "You …" and never the group form.
    func testTheOnlyAdminsOtherDeviceSeesTheYouRowThroughTheFetch() async throws {
        let rig = try rig(soleAdmin: true)

        try await refresh(rig, flag: true)
        try await refresh(rig, flag: true, revision: 4)
        try await refresh(rig, flag: false, revision: 5)

        XCTAssertEqual(
            try rows(rig),
            ["You required screenshot blocking", "You stopped requiring screenshot blocking"]
        )
        XCTAssertEqual(try rows(rig).filter { $0.contains("in this group") }, [])
    }
}
