import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS AC5 end to end over real parties, with the preceding piece's rows: Mara requires screenshot
/// blocking (MSGR-33.17-IOS's row appears once on this device), this device's Block screenshots is off so the chat is
/// locked, and the production reporter tells Mara exactly once — 1:1, never as a `sentSync`, never for a locked GROUP.
final class ScreenshotLockEndToEndTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000bb"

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
        /// This device, with an own second device registered so a `sentSync` would be visible.
        let alice: MessagingParty
        let mara: MessagingParty
        /// This device's conversation with Mara, titled "Mara".
        let conversation: String
        let reporter: ScreenshotLockReporter
    }

    private func rig() async throws -> Rig {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let mara = try MessagingFixture.party("mara", in: root)
        let device2 = try MessagingFixture.party(
            "alice-2", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        try await MessagingFixture.connect(alice, to: mara, upload: MessagingFixture.publish(mara))
        try await MessagingFixture.connect(mara, to: alice, upload: MessagingFixture.publish(alice))
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        let devices = [1, 2].map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        alice.server.on("GET /v1/devices", .json(200, #"{"devices":[\#(devices.joined(separator: ","))]}"#))
        alice.server.on(alice.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: mara.aci)
        try await alice.database.queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET title = 'Mara' WHERE id = ?", arguments: [conversation]
            )
        }
        let (messages, sender) = (alice.messages, alice.sender)
        let reporter = ScreenshotLockReporter(makeStore: { messages }, makeSender: { sender })
        return Rig(alice: alice, mara: mara, conversation: conversation, reporter: reporter)
    }

    /// Mara turns the requirement on; this device's processor applies the very batch she sent (MSGR-33.17-IOS's path).
    @discardableResult
    private func maraRequiresBlocking(_ rig: Rig, guid: String = "policy-1") async throws -> EnvelopeOutcome {
        try await rig.mara.sender.sendScreenshotPolicy(
            conversationID: rig.mara.conversations.openOrCreateDirectConversation(aci: rig.alice.aci), on: true
        )
        let batch = try XCTUnwrap(rig.mara.batches(to: rig.alice.aci).last)
        return try await rig.alice.processor.process(
            MessagingFixture.envelope(batch, from: rig.mara, guid: guid)
        )
    }

    private func bodies(_ rig: Rig) throws -> [String?] {
        try rig.alice.messages.snapshot(conversationID: rig.conversation).messages.map(\.body)
    }

    func testTheRequirementRowAppearsOnceAndMaraIsToldExactlyOnceOneToOne() async throws {
        let rig = try await rig()

        let outcome = try await maraRequiresBlocking(rig)
        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        try ScreenshotLockFixture.setBlockScreenshots(false, in: rig.alice)
        XCTAssertTrue(try rig.alice.messages.snapshot(conversationID: rig.conversation).screenshotRequirementApplies)
        await rig.reporter.pass()
        await rig.reporter.pass()
        // The policy replayed (a redelivery) after the reporter ran: still one row.
        let policyBatch = try XCTUnwrap(rig.mara.batches(to: rig.alice.aci).last)
        let replay = try await rig.alice.processor.process(
            MessagingFixture.envelope(policyBatch, from: rig.mara, guid: "policy-1")
        )
        XCTAssertEqual(replay, .duplicate)
        await rig.reporter.pass()

        // (a) the row, once.
        XCTAssertEqual(try bodies(rig), ["Mara requires screenshot blocking"])
        // (b) exactly one locked:true, addressed to Mara's device only.
        let batches = try rig.alice.batches(to: rig.mara.aci)
        XCTAssertEqual(batches.count, 1)
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [rig.mara.deviceId])
        // Mara already messaged this device (the policy), so there is a session: a plain `ciphertext` envelope.
        XCTAssertEqual(batch.messages.map(\.type), ["ciphertext"])
        let sent = try ScreenshotLockFixture.documents(sentBy: rig.alice, to: rig.mara)
        XCTAssertEqual(sent, [.screenshotLock(locked: true, timestamp: batch.timestamp)])
        // (c) never as a sentSync: nothing went to this account's own devices, and no own-device list was read.
        XCTAssertEqual(rig.alice.server.requests(rig.alice.putMessages(to: rig.alice.aci)).count, 0)
        XCTAssertEqual(rig.alice.server.requests("GET /v1/devices").count, 0)
        XCTAssertEqual(
            Self.sends(rig.alice).map(RouteStubURLProtocol.route(of:)), ["PUT /v1/messages/\(rig.mara.aci)"],
            "the only send was the 1:1 report to Mara"
        )
    }

    func testTheLockReportAddsNoRowOnTheSendersSideEither() async throws {
        let rig = try await rig()
        try await maraRequiresBlocking(rig)
        try ScreenshotLockFixture.setBlockScreenshots(false, in: rig.alice)

        await rig.reporter.pass()

        XCTAssertEqual(try bodies(rig), ["Mara requires screenshot blocking"], "reporting a lock added a row here")
    }

    /// (d) A group locked because its admins block screenshotters is never reported: no PUT to the group, no PUT to any
    /// member, and the pending query lists no group.
    func testALockedGroupChatSendsNothingToTheGroupOrAnyMember() async throws {
        let rig = try await rig()
        let member = UUID().uuidString.lowercased()
        let groupConversation = try GroupStore(database: rig.alice.database).save(
            GroupRecord(
                id: Self.groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants",
                members: [
                    GroupMember(aci: rig.alice.aci, role: .member),
                    GroupMember(aci: member, role: .admin),
                    GroupMember(aci: rig.mara.aci, role: .member),
                ],
                blockScreenshotters: true
            )
        )
        try ScreenshotLockFixture.setBlockScreenshots(false, in: rig.alice)
        XCTAssertTrue(
            rig.alice.messages.isScreenshotLocked(conversationID: groupConversation), "the group is not locked"
        )

        await rig.reporter.pass()
        await rig.reporter.activate()
        await rig.reporter.pass()
        await rig.reporter.deactivate()

        XCTAssertEqual(try rig.alice.messages.pendingScreenshotLockReports(), [], "a group chat was listed")
        let sends = Self.sends(rig.alice)
        XCTAssertEqual(sends.count, 0, "a locked group sent \(sends.map(RouteStubURLProtocol.route(of:)))")
        XCTAssertEqual(rig.alice.server.requests.filter { $0.url?.path().contains("/groups/") == true }.count, 0)
    }

    /// Every message submission this party made (`PUT /v1/messages/…` or into a group), whoever it went to; the
    /// prekey upload of the fixture's setup is not one.
    private static func sends(_ party: MessagingParty) -> [URLRequest] {
        party.server.requests.filter { request in
            let path = request.url?.path() ?? ""
            return request.httpMethod == "PUT" && (path.hasPrefix("/v1/messages") || path.contains("/groups/"))
        }
    }
}
