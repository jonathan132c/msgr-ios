import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS AC3(b) on the changing admin's OTHER device when the group has ANOTHER admin: the relay's GET names
/// no actor, so the PATCHing device sends its other devices a group `sentSync` of a `screenshotPolicy`, and they show
/// the "You …" row and never the group form — whether the sync arrives before the next fetch or after it.
final class GroupScreenshotSyncTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000ee"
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

    /// One account, two co-admin devices (phone = device 1, device 2) holding the same confirmed group.
    private struct Account {
        let phone: MessagingParty
        let device2: MessagingParty
        let phoneManager: GroupManager
        let device2Manager: GroupManager
        let device2Groups: GroupStore

        var roster: [GroupMember] {
            [
                GroupMember(aci: GroupScreenshotSyncTests.otherAdmin, role: .admin),
                GroupMember(aci: phone.aci, role: .admin),
            ]
        }
    }

    private func account() async throws -> Account {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try MessagingFixture.party(
            "device-2", in: root, aci: phone.aci, deviceId: 2, identity: phone.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        let devices = [1, 2].map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        phone.server.on("GET /v1/devices", .json(200, #"{"devices":[\#(devices.joined(separator: ","))]}"#))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        phone.server.on("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":2}"#))
        let phoneGroups = GroupStore(database: phone.database)
        let device2Groups = GroupStore(database: device2.database)
        let account = Account(
            phone: phone,
            device2: device2,
            phoneManager: GroupManager(groups: phoneGroups, sender: phone.sender, client: phone.server.client),
            device2Manager: GroupManager(groups: device2Groups, sender: device2.sender, client: device2.server.client),
            device2Groups: device2Groups
        )
        for groups in [phoneGroups, device2Groups] {
            try groups.save(
                GroupRecord(
                    id: Self.groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants",
                    members: account.roster, serverConfirmed: true
                )
            )
        }
        return account
    }

    /// The phone's admin change, and the group `sentSync` it sent its own other devices.
    private func change(_ account: Account, to on: Bool) async throws -> OutgoingMessageBatch {
        let before = try account.phone.batches(to: account.phone.aci).count
        _ = try await account.phoneManager.update(groupID: Self.groupID, GroupChange(blockScreenshotters: on))
        let batches = try account.phone.batches(to: account.phone.aci)
        XCTAssertEqual(batches.count, before + 1, "the admin's change sent no own-device copy")
        return try XCTUnwrap(batches.last)
    }

    private func deliver(
        _ sync: OutgoingMessageBatch,
        _ account: Account,
        guid: String
    ) async throws -> EnvelopeOutcome {
        try await account.device2.processor.process(
            MessagingFixture.envelope(sync, from: account.phone, toDevice: 2, guid: guid)
        )
    }

    /// Device 2's fetch of the group with `flag`, on the same co-admin roster.
    private func refreshDevice2(_ account: Account, flag: Bool, revision: Int) async throws {
        let response = GroupResponse(
            id: Self.groupID,
            revision: revision,
            members: account.roster.map(GroupManager.wire),
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: Data(repeating: 1, count: 40),
            inviteLinkApproval: false,
            blockScreenshotters: flag
        )
        try account.device2.server.replace("GET /v1/groups/\(Self.groupID)", RouteResponse(
            status: 200, body: MsgrWire.makeEncoder().encode(response)
        ))
        _ = try await account.device2Manager.refresh(groupID: Self.groupID)
    }

    /// Device 2's requirement rows: body and direction, oldest first.
    private func rows(_ account: Account) throws -> [[String?]] {
        try account.device2.database.queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT m.body, m.direction, m.status FROM messages m
                JOIN groups g ON g.conversation_id = m.conversation_id
                WHERE g.id = ? AND m.kind = 'system' AND m.system_type IS NULL AND m.body LIKE '%creenshot blocking%'
                ORDER BY m.timestamp, m.rowid
                """,
                arguments: [Self.groupID]
            ).map { [$0["body"], $0["direction"], $0["status"]] }
        }
    }

    func testTheSyncBeforeTheFetchShowsTheYouRowAndTheFetchAddsNoGroupRow() async throws {
        let account = try await account()

        let sync = try await change(account, to: true)
        let outcome = try await deliver(sync, account, guid: "group-sync-1")
        try await refreshDevice2(account, flag: true, revision: 2)

        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        XCTAssertEqual(try rows(account), [["You required screenshot blocking", "outgoing", "sent"]])
        XCTAssertEqual(try account.device2Groups.group(id: Self.groupID)?.blockScreenshotters, true)
    }

    func testTheSyncAfterTheFetchRewritesTheGroupRowIntoTheYouRow() async throws {
        let account = try await account()

        let sync = try await change(account, to: true)
        try await refreshDevice2(account, flag: true, revision: 2)
        XCTAssertEqual(
            try rows(account).map { $0[0] }, ["Screenshot blocking is now required in this group"],
            "precondition: with another admin the fetch alone cannot attribute the change"
        )
        _ = try await deliver(sync, account, guid: "group-sync-1")

        XCTAssertEqual(try rows(account), [["You required screenshot blocking", "outgoing", "sent"]])
    }

    func testTurningItOffShowsTheYouStoppedRow() async throws {
        let account = try await account()
        _ = try await deliver(change(account, to: true), account, guid: "group-sync-1")
        account.phone.server.replace("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":3}"#))

        _ = try await deliver(change(account, to: false), account, guid: "group-sync-2")
        try await refreshDevice2(account, flag: false, revision: 3)

        XCTAssertEqual(try rows(account).map { $0[0] }, [
            "You required screenshot blocking", "You stopped requiring screenshot blocking",
        ])
    }

    func testAReplayedSyncAddsNothing() async throws {
        let account = try await account()
        let sync = try await change(account, to: true)
        _ = try await deliver(sync, account, guid: "group-sync-1")

        let replay = try await deliver(sync, account, guid: "group-sync-1")

        XCTAssertEqual(replay, .duplicate)
        XCTAssertEqual(try rows(account).count, 1)
    }

    /// MSGR-11.263-IOS: the copies reach the other device out of order (S1 on, S2 off, S3 on; S3 first, then the late
    /// S2): the newest stamp wins, so the late "off" neither lowers the flag nor writes a "You stopped" row. If S2 and
    /// S3 share a millisecond the tie rule still rejects S2, because "0" never beats "1".
    func testAnOutOfOrderOlderSyncDoesNotUndoANewerOne() async throws {
        let account = try await account()
        _ = try await deliver(change(account, to: true), account, guid: "group-sync-s1")
        account.phone.server.replace("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":3}"#))
        let older = try await change(account, to: false)
        account.phone.server.replace("PATCH /v1/groups/\(Self.groupID)", .json(200, #"{"revision":4}"#))
        let newer = try await change(account, to: true)

        _ = try await deliver(newer, account, guid: "group-sync-s3")
        let late = try await deliver(older, account, guid: "group-sync-s2")

        XCTAssertEqual(late, .applied(.screenshotPolicyApplied), "the late copy is still recorded by its guid")
        XCTAssertEqual(try account.device2Groups.group(id: Self.groupID)?.blockScreenshotters, true)
        XCTAssertEqual(try rows(account).map { $0[0] }, ["You required screenshot blocking"])
    }

    func testAnOlderGroupRowIsNotRewritten() async throws {
        let account = try await account()
        // The other admin required it earlier (group form, seen by fetch), then released it; then this account
        // requires it again and the fetch lands first: only the latest row (this change's) is attributed.
        try await refreshDevice2(account, flag: true, revision: 2)
        try await refreshDevice2(account, flag: false, revision: 3)
        let sync = try await change(account, to: true)
        try await refreshDevice2(account, flag: true, revision: 4)

        _ = try await deliver(sync, account, guid: "group-sync-1")

        XCTAssertEqual(try rows(account).map { $0[0] }, [
            "Screenshot blocking is now required in this group",
            "Screenshot blocking is no longer required in this group",
            "You required screenshot blocking",
        ])
    }
}
