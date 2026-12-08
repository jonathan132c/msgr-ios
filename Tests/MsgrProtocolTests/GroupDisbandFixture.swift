import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// Records the message ids a wipe hands the notification seam (MSGR-33.15-IOS).
actor RecordingGroupNotifications: GroupNotificationCancelling {
    private(set) var cancelled: [[String]] = []

    func cancelNotifications(messageIDs: [String]) async {
        cancelled.append(messageIDs)
    }
}

/// Alice (the group's admin) and Bob (a member holding the group, one stored group text from Alice), with a 1:1
/// session Alice → Bob, Bob's `GroupWiper` over his stub server and a recording notification seam.
struct GroupDisbandFixture {
    static let groupID = "00000000-0000-4000-8000-0000000000aa"
    static var groupRoute: String {
        "GET /v1/groups/\(groupID)"
    }

    let alice: MessagingParty
    let bob: MessagingParty
    let groups: GroupStore
    let wiper: GroupWiper
    let notifications: RecordingGroupNotifications
    let groupMessage: String

    init(in root: URL) async throws {
        alice = try MessagingFixture.party("alice", in: root)
        bob = try MessagingFixture.party("bob", in: root)
        let upload = try await MessagingFixture.publish(bob)
        try MessagingFixture.connect(alice, to: bob, upload: upload)
        groups = GroupStore(database: bob.database)
        try groups.save(
            GroupRecord(
                id: Self.groupID,
                key: Data(repeating: 7, count: 32),
                revision: 1,
                name: "Tenants",
                members: [GroupMember(aci: alice.aci, role: .admin), GroupMember(aci: bob.aci, role: .member)]
            )
        )
        guard case let .storedText(message, _) = try bob.messages.apply(
            .groupText(groupID: Self.groupID, timestamp: 1, body: "hi", quote: nil, expireTimerSeconds: nil),
            guid: "seed", sourceAci: alice.aci, sourceDeviceId: 1, receivedAt: 1
        ) else { throw MsgrStorageError.writeFailed }
        groupMessage = message
        notifications = RecordingGroupNotifications()
        wiper = GroupWiper(
            messages: bob.messages, groups: groups, client: bob.server.client, notifications: notifications
        )
        await bob.processor.setDisbandHandler(wiper)
    }

    /// Alice's `groupDisband` for the group, as the relay delivers it to Bob (1:1, envelope type ciphertext).
    func disbandEnvelope(groupID: String = Self.groupID) async throws -> IncomingEnvelope {
        try await alice.sender.submit(
            .groupDisband(groupId: groupID, timestamp: alice.sender.nextTimestamp()),
            timestamp: alice.sender.nextTimestamp(),
            to: bob.aci
        )
        return try MessagingFixture.lastEnvelope(from: alice, to: bob)
    }

    /// Bob's `GET /groups/{id}` answers the group (Alice admin, Bob member).
    func serveGroup(status: Int = 200) throws {
        let served = GroupResponse(
            id: Self.groupID,
            revision: 1,
            members: [GroupMemberWire(aci: alice.aci, role: "admin"), GroupMemberWire(aci: bob.aci, role: "member")],
            permissions: GroupManager.wire(.defaults),
            stateCiphertext: Data(repeating: 1, count: 40),
            inviteLinkApproval: false
        )
        try bob.server.on(Self.groupRoute, RouteResponse(status: status, body: MsgrWire.makeEncoder().encode(served)))
    }

    /// Drops `aci` from Bob's stored roster of the group (a removed member, as far as Bob knows).
    func removeFromRoster(_ aci: String) throws {
        try bob.database.queue.write { db in
            try db.execute(
                sql: "DELETE FROM group_members WHERE group_id = ? AND aci = ?",
                arguments: [Self.groupID, aci]
            )
        }
    }

    func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try bob.database.queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }

    /// Bob still holds the group, its conversation and its message.
    func assertGroupKept(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertNotNil(try groups.group(id: Self.groupID), "the group was deleted", file: file, line: line)
        XCTAssertEqual(
            try count("SELECT COUNT(*) FROM messages WHERE id = ?", [groupMessage]), 1,
            "the group's message was deleted", file: file, line: line
        )
        XCTAssertFalse(try bob.messages.isGroupWiped(Self.groupID), file: file, line: line)
    }

    /// Nothing about the disband touched Alice's 1:1 chat on Bob's device: no conversation (so no message request).
    func assertNoDirectChatWithAlice(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(
            try count("SELECT COUNT(*) FROM conversations WHERE kind = 'direct' AND recipient_aci = ?", [alice.aci]), 0,
            "the disband created a 1:1 conversation (a message request) for its sender", file: file, line: line
        )
        XCTAssertEqual(
            try count("SELECT COUNT(*) FROM messages WHERE sender_aci = ? AND guid != 'seed'", [alice.aci]), 0,
            "the disband wrote a message row", file: file, line: line
        )
    }
}
