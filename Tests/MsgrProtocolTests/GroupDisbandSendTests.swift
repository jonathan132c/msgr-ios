import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.4-IOS AC3 / AC4 (protocol half) over the real encrypted store and the route stub: Alice (admin) disbands the
/// group she made with Bob and Carol. After `DELETE /groups/{id}` answers 204, ONE `groupDisband` goes 1:1 (an ordinary
/// session envelope, never `sync`) to Bob, to Carol and to Alice's own linked device 2 — never to device 1, the
/// sender — and only then the ONE wipe removes the conversation, its messages, its attachment FILE and its keys,
/// creating no 1:1 chat. A 403 or a network failure sends nothing and deletes nothing; a 404 wipes and sends nothing.
final class GroupDisbandSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let fileID = "1a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"

    private static func devices(_ ids: [Int]) -> String {
        let entries = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return #"{"devices":["# + entries.joined(separator: ",") + "]}"
    }

    private struct Scene {
        let group: GroupScenario
        let device2: MessagingParty
        let manager: GroupManager
        let files: WipeProbe
        let file: URL
        let groupMessage: String
        /// How many requests Alice's stub had seen before `disband` ran.
        let before: Int

        var alice: MessagingParty {
            group.alice.party
        }

        var deleteRoute: String {
            "DELETE /v1/groups/\(group.id)"
        }

        /// The routes Alice requested since `before`, in order.
        var routesSince: [String] {
            alice.server.requests.dropFirst(before).map(RouteStubURLProtocol.route(of:))
        }

        func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
            try alice.database.queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
        }
    }

    /// Removes attachment files from `directory` and records how many requests Alice's stub had seen at that moment.
    private final class WipeProbe: AttachmentFileRemoving, @unchecked Sendable {
        private let lock = NSLock()
        private let directory: URL
        private let requests: @Sendable () -> Int
        private var seen: Int?

        init(directory: URL, requests: @escaping @Sendable () -> Int) {
            self.directory = directory
            self.requests = requests
        }

        var requestsAtWipe: Int? {
            lock.withLock { seen }
        }

        func removeAttachmentFiles(messageID _: String, fileIDs: [String]) {
            lock.withLock { seen = requests() }
            for id in fileIDs {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).bin"))
            }
        }
    }

    private func scene(
        delete: RouteResponse = ProtocolFixture.accepted,
        ownDevices: [Int] = [1, 2]
    ) async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let device2 = try MessagingFixture.party(
            "alice-desktop", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        alice.server.on("GET /v1/devices", .json(200, Self.devices(ownDevices)))
        alice.server.on(alice.putMessages(to: alice.aci), ProtocolFixture.accepted)
        alice.server.on("DELETE /v1/groups/\(group.id)", delete)
        let (message, file) = try seedAttachment(group, root: root)
        let server = alice.server
        let probe = WipeProbe(directory: root) { server.requests.count }
        let wiper = GroupWiper(
            messages: MessageStore(database: alice.database, attachmentFiles: probe),
            groups: group.alice.groups,
            client: alice.server.client,
            notifications: RecordingGroupNotifications()
        )
        let manager = GroupManager(
            groups: group.alice.groups, sender: alice.sender, client: alice.server.client, wiper: wiper
        )
        return Scene(
            group: group, device2: device2, manager: manager, files: probe, file: file, groupMessage: message,
            before: alice.server.requests.count
        )
    }

    /// Bob's stored photo in the group conversation on Alice's device: its row and its file.
    private func seedAttachment(_ group: GroupScenario, root: URL) throws -> (message: String, file: URL) {
        let alice = group.alice.party
        guard case let .storedAttachment(message, _) = try alice.messages.apply(
            .groupAttachment(
                groupID: group.id, documentGroupID: group.id, timestamp: 11, body: nil,
                attachments: [
                    NewAttachment(
                        remoteID: UUID().uuidString.lowercased(), contentType: "image/jpeg", size: 5,
                        viewOnce: false, digest: Data(count: 32), transportKey: Data(count: 32),
                        transportNonce: Data(count: 12), state: .pending
                    ),
                ],
                expireTimerSeconds: nil
            ),
            guid: "seed-file", sourceAci: group.bob.party.aci, sourceDeviceId: 1, receivedAt: 11
        ) else { throw MsgrStorageError.writeFailed }
        try alice.database.queue.write { db in
            try db.execute(
                sql: "UPDATE attachments SET local_file = ?, state = 'stored' WHERE message_id = ?",
                arguments: [Self.fileID, message]
            )
        }
        let file = root.appendingPathComponent("\(Self.fileID).bin")
        try Data("photo".utf8).write(to: file)
        return (message, file)
    }

    func testAConfirmedDisbandDeletesOnceThenSendsOneEnvelopePerOtherDeviceThenWipes() async throws {
        let scene = try await scene()
        let alice = scene.alice
        let bob = scene.group.bob.party
        let carol = scene.group.carol.party

        try await scene.manager.disband(groupID: scene.group.id)

        let routes = scene.routesSince
        XCTAssertEqual(routes.filter { $0 == scene.deleteRoute }.count, 1, "expected exactly one DELETE")
        let deleteIndex = try XCTUnwrap(routes.firstIndex(of: scene.deleteRoute))
        for aci in [bob.aci, carol.aci, alice.aci] {
            let puts = routes.indices.filter { routes[$0] == alice.putMessages(to: aci) }
            XCTAssertEqual(puts.count, 1, "expected one PUT /messages/\(aci)")
            XCTAssertTrue(puts.allSatisfy { $0 > deleteIndex }, "a groupDisband left before the DELETE answered")
        }
        XCTAssertEqual(scene.files.requestsAtWipe, alice.server.requests.count, "the wipe ran before the last send")

        for aci in [bob.aci, carol.aci] {
            let batch = try XCTUnwrap(alice.batches(to: aci).last)
            XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [1])
            XCTAssertTrue(batch.messages.allSatisfy { ["prekey", "ciphertext"].contains($0.type) }, "not 1:1")
        }
        let own = try XCTUnwrap(alice.batches(to: alice.aci).last)
        XCTAssertEqual(own.messages.map(\.destinationDeviceId), [2], "the sending device was addressed")
        XCTAssertFalse(own.messages.contains { $0.type == EnvelopeProcessor.syncType }, "the own copy was typed sync")

        XCTAssertNil(try scene.group.alice.groups.group(id: scene.group.id), "the group was kept")
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM conversations WHERE kind = 'group'"), 0)
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM messages WHERE id = ?", [scene.groupMessage]), 0)
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM attachments"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scene.file.path), "the attachment file was kept")
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM sender_keys"), 0, "the sender keys were kept")
        XCTAssertTrue(try alice.messages.isGroupWiped(scene.group.id))
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM conversations WHERE kind = 'direct'"), 0, "a 1:1 chat")
        XCTAssertEqual(try scene.count("SELECT COUNT(*) FROM messages"), 0, "a row was written")
    }

    /// The copies decrypt as the group's `groupDisband` at a member and at Alice's own linked device, and each records
    /// a pending disband there — no row, no conversation, no request.
    func testEveryCopyIsTheGroupsDisbandAtTheMemberAndTheOwnLinkedDevice() async throws {
        let scene = try await scene()
        let alice = scene.alice
        let bob = scene.group.bob
        for envelope in try scene.group.oneToOneEnvelopes(to: bob) {
            _ = try await bob.party.processor.process(envelope)
        }
        let roster = [
            GroupMember(aci: alice.aci, role: .admin),
            GroupMember(aci: bob.party.aci, role: .member),
            GroupMember(aci: scene.group.carol.party.aci, role: .member),
        ]
        let held = GroupRecord(
            id: scene.group.id, key: Data(repeating: 7, count: 32), revision: 1, name: "T", members: roster
        )
        try bob.groups.save(held)
        try GroupStore(database: scene.device2.database).save(held)

        try await scene.manager.disband(groupID: scene.group.id)

        let toBob = try MessagingFixture.lastEnvelope(from: alice, to: bob.party)
        let bobOutcome = try await bob.party.processor.process(toBob)
        XCTAssertEqual(bobOutcome, .applied(.groupDisbandRecorded(groupID: scene.group.id)))
        let ownBatch = try XCTUnwrap(alice.batches(to: alice.aci).last)
        let toDevice2 = try MessagingFixture.envelope(ownBatch, from: alice, toDevice: 2)
        let ownOutcome = try await scene.device2.processor.process(toDevice2)
        XCTAssertEqual(ownOutcome, .applied(.groupDisbandRecorded(groupID: scene.group.id)))
        let directAtBob = try await bob.party.database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM conversations WHERE kind = 'direct'") ?? 0
        }
        XCTAssertEqual(directAtBob, 0, "the disband created a 1:1 chat (a message request) at the member")
    }

    /// An account with no other device sends no own-aci batch at all.
    func testASingleDeviceAccountSendsNoOwnCopy() async throws {
        let scene = try await scene(ownDevices: [1])

        try await scene.manager.disband(groupID: scene.group.id)

        let routes = scene.routesSince
        XCTAssertFalse(routes.contains(scene.alice.putMessages(to: scene.alice.aci)), "an own copy went out")
        let toBob = scene.alice.putMessages(to: scene.group.bob.party.aci)
        XCTAssertEqual(routes.filter { $0 == toBob }.count, 1)
        XCTAssertNil(try scene.group.alice.groups.group(id: scene.group.id))
    }

    func testAForbiddenDeleteSendsNothingAndDeletesNothing() async throws {
        let scene = try await scene(delete: .json(403, "{}"))
        do throws(GroupFailure) {
            try await scene.manager.disband(groupID: scene.group.id)
            XCTFail("a 403 disbanded")
        } catch {
            XCTAssertEqual(error, .forbidden)
        }
        try assertNothingSentOrDeleted(scene)
    }

    func testANetworkFailureSendsNothingAndDeletesNothing() async throws {
        let scene = try await scene(delete: .transportFailure)
        do throws(GroupFailure) {
            try await scene.manager.disband(groupID: scene.group.id)
            XCTFail("a failed DELETE disbanded")
        } catch {
            XCTAssertEqual(error, .network)
        }
        try assertNothingSentOrDeleted(scene)
    }

    /// The group is already gone on the server: the ONE wipe runs, and nobody is sent anything.
    func testANotFoundDeleteWipesAndSendsNothing() async throws {
        let scene = try await scene(delete: .json(404, "{}"))

        try await scene.manager.disband(groupID: scene.group.id)

        XCTAssertEqual(scene.routesSince, [scene.deleteRoute], "a 404 still sent documents")
        XCTAssertNil(try scene.group.alice.groups.group(id: scene.group.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scene.file.path))
    }

    private func assertNothingSentOrDeleted(_ scene: Scene, line: UInt = #line) throws {
        XCTAssertEqual(scene.routesSince, [scene.deleteRoute], "something besides the DELETE went out", line: line)
        XCTAssertNotNil(try scene.group.alice.groups.group(id: scene.group.id), "the group was deleted", line: line)
        let kept = try scene.count("SELECT COUNT(*) FROM messages WHERE id = ?", [scene.groupMessage])
        XCTAssertEqual(kept, 1, "the message was deleted", line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scene.file.path), "the file was deleted", line: line)
        XCTAssertFalse(try scene.alice.messages.isGroupWiped(scene.group.id), line: line)
        XCTAssertNil(scene.files.requestsAtWipe, "the wipe ran", line: line)
    }
}

extension GroupDisbandSendTests {
    /// MSGR-11.232-IOS (nit 2): the own-device copy runs alongside the member fan-out, never behind it — with Bob's
    /// copy parked on the relay, Alice's own PUT still arrives; the order invariants above hold once both answer.
    func testTheOwnCopyIsNotSerializedBehindTheFanOut() async throws {
        let scene = try await scene()
        let alice = scene.alice
        let toBob = alice.putMessages(to: scene.group.bob.party.aci)
        let toOwn = alice.putMessages(to: alice.aci)
        let bobParked = expectation(description: "Bob's groupDisband PUT is parked at the relay")
        let ownArrived = expectation(description: "the own-device PUT arrived while Bob's copy is parked")
        alice.server.hold(toBob) { bobParked.fulfill() }
        // The own PUT is held only to signal its arrival, then answered at once — so a serialized send (the own copy
        // starting after Bob's answer) still finishes once Bob is released, and this case fails instead of hanging.
        let server = alice.server
        server.hold(toOwn) {
            ownArrived.fulfill()
            server.release(toOwn)
        }
        let manager = scene.manager
        let groupID = scene.group.id
        let disband = Task { try await manager.disband(groupID: groupID) }

        await fulfillment(of: [bobParked], timeout: 10)
        await fulfillment(of: [ownArrived], timeout: 10)
        XCTAssertNil(scene.files.requestsAtWipe, "the wipe ran while a copy was still in flight")
        alice.server.release(toBob)
        try await disband.value

        let routes = scene.routesSince
        let deleteIndex = try XCTUnwrap(routes.firstIndex(of: scene.deleteRoute))
        for route in [toBob, toOwn] {
            let puts = routes.indices.filter { routes[$0] == route }
            XCTAssertEqual(puts.count, 1, "expected one \(route)")
            XCTAssertTrue(puts.allSatisfy { $0 > deleteIndex }, "a groupDisband left before the DELETE answered")
        }
        XCTAssertEqual(scene.files.requestsAtWipe, alice.server.requests.count, "the wipe ran before the last send")
        let own = try XCTUnwrap(alice.batches(to: alice.aci).last)
        XCTAssertEqual(own.messages.map(\.destinationDeviceId), [2], "the sending device was addressed")
        XCTAssertNil(try scene.group.alice.groups.group(id: scene.group.id), "the group was kept")
    }
}
