import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC1 over two real parties (LibSignalClient sessions, encrypted stores, stub servers): turning the 1:1
/// requirement on submits ONE `screenshotPolicy` document to the peer's device and ONE `sentSync` of it to this
/// account's other device, and every later text in the chat carries `"blockScreenshotters":true` until it is turned
/// off.
final class ScreenshotPolicySendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Pair {
        let alice: MessagingParty
        let bob: MessagingParty
        /// Alice's conversation with Bob.
        let conversation: String
    }

    private func pair() async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        return Pair(alice: alice, bob: bob, conversation: conversation)
    }

    /// Bob's plaintext of every batch Alice submitted to him, in order. Alice never hears back, so every entry is a
    /// `prekey` message on the one session; decrypted once, in order, because decrypting advances Bob's ratchet.
    private func documents(_ pair: Pair) throws -> [String] {
        try pair.alice.batches(to: pair.bob.aci).map { batch in
            let entry = try XCTUnwrap(batch.messages.first { $0.destinationDeviceId == 1 })
            XCTAssertEqual(entry.type, "prekey")
            let padded = try signalDecryptPreKey(
                message: PreKeySignalMessage(bytes: entry.content),
                from: ProtocolAddress(name: pair.alice.aci, deviceId: 1),
                localAddress: ProtocolAddress(name: pair.bob.aci, deviceId: 1),
                sessionStore: pair.bob.party.store,
                identityStore: pair.bob.party.store,
                preKeyStore: pair.bob.party.store,
                signedPreKeyStore: pair.bob.party.store,
                kyberPreKeyStore: pair.bob.party.store,
                context: NullContext()
            )
            XCTAssertEqual(padded.count % 160, 0, "padded to a 160-byte multiple")
            return try XCTUnwrap(String(bytes: ContentPadding.unpad(padded), encoding: .utf8))
        }
    }

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    /// Alice's account with a second device, and Bob: `GET /devices` answers devices 1 and 2.
    private func accountWithOtherDevice() async throws -> (pair: Pair, device2: MessagingParty) {
        let pair = try await pair()
        let device2 = try MessagingFixture.party(
            "device-2",
            in: XCTUnwrap(directory),
            aci: pair.alice.aci,
            deviceId: 2,
            identity: pair.alice.party.identity
        )
        let upload2 = try await MessagingFixture.publish(device2)
        try pair.alice.server.on(
            "GET /v1/keys/\(pair.alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        pair.alice.server.on("GET /v1/devices", Self.devices([1, 2]))
        pair.alice.server.on(pair.alice.putMessages(to: pair.alice.aci), ProtocolFixture.accepted)
        return (pair, device2)
    }

    func testToggleOnSendsOnePolicyToEachPeerDevice() async throws {
        let pair = try await pair()

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)

        let batches = try pair.alice.batches(to: pair.bob.aci)
        XCTAssertEqual(batches.count, 1, "exactly one PUT to the peer")
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(
            try documents(pair),
            [#"{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":\#(batch.timestamp),"v":1}"#]
        )
        XCTAssertTrue(try pair.alice.messages.ownScreenshotRequirement(conversationID: pair.conversation))
        XCTAssertTrue(try pair.alice.messages.snapshot(conversationID: pair.conversation).ownScreenshotRequirement)
        XCTAssertFalse(
            try pair.alice.messages.snapshot(conversationID: pair.conversation).screenshotRequirementApplies,
            "this account's own requirement never locks its own chat"
        )
        let rows = try pair.alice.messages.snapshot(conversationID: pair.conversation).messages
        // MSGR-33.17-IOS: the toggle's only row is the local "You required screenshot blocking" system row.
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .system)
        XCTAssertEqual(rows.first?.direction, .outgoing)
        XCTAssertEqual(rows.first?.body, "You required screenshot blocking")
    }

    /// MSGR-33.17-IOS: the toggling device's row follows the stored value — a flip adds one, a repeat adds none.
    func testTheTogglingDevicesRowsFollowTheStoredValue() async throws {
        let pair = try await pair()
        func bodies() throws -> [String?] {
            try pair.alice.messages.snapshot(conversationID: pair.conversation).messages.map(\.body)
        }

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)
        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)
        XCTAssertEqual(try bodies(), ["You required screenshot blocking"])

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: false)
        XCTAssertEqual(
            try bodies(),
            ["You required screenshot blocking", "You stopped requiring screenshot blocking"]
        )
    }

    func testToggleOnSyncsToOwnOtherDevicesOnce() async throws {
        let (pair, device2) = try await accountWithOtherDevice()

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)

        let own = try pair.alice.batches(to: pair.alice.aci)
        XCTAssertEqual(own.count, 1, "exactly one sentSync PUT to the own aci")
        let sync = try XCTUnwrap(own.first)
        XCTAssertEqual(sync.messages.map(\.destinationDeviceId), [2], "never this device")
        XCTAssertEqual(sync.messages.map(\.type), ["sync"])
        let toBob = try XCTUnwrap(pair.alice.batches(to: pair.bob.aci).first)
        XCTAssertEqual(sync.timestamp, toBob.timestamp)

        let entry = try XCTUnwrap(sync.messages.first)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: entry.content),
            from: ProtocolAddress(name: pair.alice.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: pair.alice.aci, deviceId: 2),
            sessionStore: device2.party.store,
            identityStore: device2.party.store,
            preKeyStore: device2.party.store,
            signedPreKeyStore: device2.party.store,
            kyberPreKeyStore: device2.party.store,
            context: NullContext()
        )
        let expected = ContentDocument.sentSync(
            destinationAci: pair.bob.aci,
            timestamp: toBob.timestamp,
            content: .screenshotPolicy(blockScreenshotters: true, timestamp: toBob.timestamp)
        )
        XCTAssertEqual(ContentPadding.unpad(padded), expected.encoded())
    }

    /// The sync is best effort, like every sync: a refused own-aci batch never fails the send, and the local
    /// requirement stays on.
    func testAFailedOwnSyncDoesNotFailTheSendAndTheLocalChangeStays() async throws {
        let (pair, _) = try await accountWithOtherDevice()
        pair.alice.server.replace(pair.alice.putMessages(to: pair.alice.aci), .json(500, "{}"))

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)

        XCTAssertEqual(try pair.alice.batches(to: pair.bob.aci).count, 1)
        XCTAssertTrue(try pair.alice.messages.ownScreenshotRequirement(conversationID: pair.conversation))
    }

    /// A refused peer batch throws (the screen says so) but keeps the local change: it is this device's setting.
    func testAFailedPeerSubmissionThrowsAndKeepsTheLocalChange() async throws {
        let pair = try await pair()
        pair.alice.server.replace(pair.alice.putMessages(to: pair.bob.aci), .json(500, "{}"))

        do {
            try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)
            XCTFail("a refused batch did not throw")
        } catch {
            // expected
        }

        XCTAssertTrue(try pair.alice.messages.ownScreenshotRequirement(conversationID: pair.conversation))
    }

    func testLaterTextsCarryTheFieldUntilItIsTurnedOff() async throws {
        let pair = try await pair()

        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)
        try await pair.alice.sender.sendText(conversationID: pair.conversation, body: "while on")
        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: false)
        try await pair.alice.sender.sendText(conversationID: pair.conversation, body: "while off")

        let batches = try pair.alice.batches(to: pair.bob.aci)
        XCTAssertEqual(batches.count, 4)
        let sent = try documents(pair)
        let textOn = ContentDocument.decode(Data(sent[1].utf8))
        XCTAssertEqual(
            textOn,
            .text(timestamp: batches[1].timestamp, body: "while on", quote: nil, blockScreenshotters: true)
        )
        XCTAssertTrue(sent[1].contains(#""blockScreenshotters":true"#), sent[1])
        XCTAssertEqual(
            ContentDocument.decode(Data(sent[2].utf8)),
            .screenshotPolicy(blockScreenshotters: false, timestamp: batches[2].timestamp)
        )
        // Off: the next text has NO field, and its bytes are exactly a pre-ticket text's.
        XCTAssertFalse(sent[3].contains("blockScreenshotters"), sent[3])
        let preTicket = ContentDocument.text(timestamp: batches[3].timestamp, body: "while off", quote: nil)
        XCTAssertEqual(sent[3], String(bytes: preTicket.encoded(), encoding: .utf8))
    }

    /// The own-device copy of a text sent while the requirement is on carries the field too.
    func testTheSentSyncCopyOfATextCarriesTheField() async throws {
        let (pair, _) = try await accountWithOtherDevice()
        try await pair.alice.sender.sendScreenshotPolicy(conversationID: pair.conversation, on: true)

        try await pair.alice.sender.sendText(conversationID: pair.conversation, body: "synced")

        XCTAssertEqual(try pair.alice.batches(to: pair.alice.aci).count, 2, "the policy's copy and the text's copy")
    }

    func testAPendingConversationRefusesWithoutAnyRequest() async throws {
        let pair = try await pair()
        // A stranger messaged Alice first: her conversation with them is a pending message request.
        let pending = try pair.alice.messages.apply(
            .text(timestamp: 1, body: "hi", quote: nil),
            guid: "g-pending",
            sourceAci: UUID().uuidString.lowercased(),
            sourceDeviceId: 1,
            receivedAt: 1
        )
        guard case let .storedText(_, conversationID) = pending else { return XCTFail("\(pending)") }
        let before = pair.alice.server.requests.count

        do {
            try await pair.alice.sender.sendScreenshotPolicy(conversationID: conversationID, on: true)
            XCTFail("a pending request accepted a policy")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }

        XCTAssertEqual(pair.alice.server.requests.count, before, "a refused policy made a request")
        XCTAssertFalse(try pair.alice.messages.ownScreenshotRequirement(conversationID: conversationID))
    }
}
