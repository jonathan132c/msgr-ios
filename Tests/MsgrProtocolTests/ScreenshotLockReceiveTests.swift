import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS AC2 / AC3 through the production `EnvelopeProcessor` over real parties: a `screenshotLock` from one
/// of the peer's devices decrypts and is applied per SENDING DEVICE (newest timestamp wins, the chat's flag holds
/// while any device is locked), and it is never a row, an unread count, a conversation, a request or a notification.
final class ScreenshotLockReceiveTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// This device (`me`) and the peer's two devices, `mara` (1) and `maraTablet` (2): one account, one identity.
    private struct Setup {
        let me: MessagingParty
        let mara: MessagingParty
        let maraTablet: MessagingParty
        /// This device's conversation with Mara.
        let conversation: String
    }

    private func setup(meHasTheChat: Bool = true) async throws -> Setup {
        let root = try XCTUnwrap(directory)
        let me = try MessagingFixture.party("me", in: root)
        let mara = try MessagingFixture.party("mara", in: root)
        let tablet = try MessagingFixture.party(
            "mara-tablet", in: root, aci: mara.aci, deviceId: 2, identity: mara.party.identity
        )
        let upload = try await MessagingFixture.publish(me)
        try MessagingFixture.connect(mara, to: me, upload: upload)
        // The tablet opens its session with a different one-time key than Mara's phone consumed.
        try tablet.server.on(
            "GET /v1/keys/\(me.aci)/*",
            MessagingFixture.bundle(upload, [
                MessagingFixture.device(upload, deviceId: me.deviceId, registrationId: me.registrationId, oneTime: 1),
            ])
        )
        tablet.server.on(tablet.putMessages(to: me.aci), ProtocolFixture.accepted)
        let conversation = meHasTheChat ? try me.conversations.openOrCreateDirectConversation(aci: mara.aci) : ""
        return Setup(me: me, mara: mara, maraTablet: tablet, conversation: conversation)
    }

    /// `sender` sends `document` to this device and this device's processor applies it; returns the outcome.
    @discardableResult
    private func deliver(
        _ document: ContentDocument,
        from sender: MessagingParty,
        to setup: Setup,
        envelopeType: String? = nil,
        guid: String = UUID().uuidString
    ) async throws -> EnvelopeOutcome {
        try await sender.sender.submit(
            encoded: document.encoded(), timestamp: sender.sender.nextTimestamp(), to: setup.me.aci,
            envelopeType: envelopeType
        )
        let batch = try XCTUnwrap(sender.batches(to: setup.me.aci).last)
        return try await setup.me.processor.process(MessagingFixture.envelope(batch, from: sender, guid: guid))
    }

    private func lock(_ locked: Bool, at timestamp: Int64) -> ContentDocument {
        .screenshotLock(locked: locked, timestamp: timestamp)
    }

    private func flag(_ setup: Setup) throws -> Bool {
        try setup.me.messages.snapshot(conversationID: setup.conversation).peerReportsScreenshotLock
    }

    private func count(_ setup: Setup, _ sql: String) throws -> Int {
        try setup.me.database.queue.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }

    // MARK: - AC2

    func testALockFromOneDeviceIsAppliedAnnounceFreeAndDecryptsCleanly() async throws {
        let setup = try await setup()

        let outcome = try await deliver(lock(true, at: 100), from: setup.mara, to: setup)

        XCTAssertEqual(outcome, .applied(.screenshotLockApplied), "a decrypt failure would be an Undecryptable row")
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome), "a lock report owes a notification")
        XCTAssertTrue(try flag(setup))
    }

    func testANewerFalseFromThatDeviceRemovesIt() async throws {
        let setup = try await setup()
        try await deliver(lock(true, at: 100), from: setup.mara, to: setup)

        try await deliver(lock(false, at: 200), from: setup.mara, to: setup)

        XCTAssertFalse(try flag(setup))
    }

    func testNeitherReportCreatesAMessageRowAnUnreadCountOrAConversation() async throws {
        let setup = try await setup()
        let before = try setup.me.messages.snapshot(conversationID: setup.conversation)

        let first = try await deliver(lock(true, at: 100), from: setup.mara, to: setup, guid: "lock-1")
        let second = try await deliver(lock(false, at: 200), from: setup.mara, to: setup, guid: "lock-2")

        for outcome in [first, second] {
            XCTAssertEqual(outcome, .applied(.screenshotLockApplied))
        }
        let after = try setup.me.messages.snapshot(conversationID: setup.conversation)
        XCTAssertEqual(after.messages.count, before.messages.count, "a lock report became a row")
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM messages"), 0)
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM conversations"), 1)
        XCTAssertEqual(try count(setup, "SELECT unread_count FROM conversations"), 0)
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM messages WHERE system_type IS NOT NULL"), 0)
        XCTAssertEqual(after.requestState, .accepted)
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: "lock-1"))
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: "lock-2"))
    }

    func testAReplayedGuidIsADuplicate() async throws {
        let setup = try await setup()
        try await deliver(lock(true, at: 100), from: setup.mara, to: setup, guid: "once")
        let batch = try XCTUnwrap(setup.mara.batches(to: setup.me.aci).last)

        let replay = try await setup.me.processor.process(
            MessagingFixture.envelope(batch, from: setup.mara, guid: "once")
        )

        XCTAssertEqual(replay, .duplicate)
    }

    // MARK: - AC3

    /// The device is part of the key: a `false` from the tablet never clears the phone's `true`, and the flag only goes
    /// once EVERY device's newest report is `false`.
    func testTheFlagHoldsWhileAnyOfThePeersDevicesIsLocked() async throws {
        let setup = try await setup()

        try await deliver(lock(true, at: 100), from: setup.mara, to: setup)
        try await deliver(lock(false, at: 200), from: setup.maraTablet, to: setup)
        XCTAssertTrue(try flag(setup), "the tablet's false cleared the phone's true")

        try await deliver(lock(false, at: 110), from: setup.mara, to: setup)
        XCTAssertFalse(try flag(setup), "every device's newest is false")

        try await deliver(lock(true, at: 210), from: setup.maraTablet, to: setup)
        XCTAssertTrue(try flag(setup))
        let devices = try await setup.me.database.queue.read { db in
            try Int.fetchAll(db, sql: "SELECT device_id FROM screenshot_lock_reports ORDER BY device_id")
        }
        XCTAssertEqual(devices, [1, 2], "each sending device keeps its own row")
    }

    func testAnOlderReportFromADeviceIsIgnored() async throws {
        let setup = try await setup()
        try await deliver(lock(true, at: 300), from: setup.mara, to: setup)

        let outcome = try await deliver(lock(false, at: 200), from: setup.mara, to: setup)

        XCTAssertEqual(outcome, .applied(.screenshotLockApplied))
        XCTAssertTrue(try flag(setup))
    }

    // MARK: - Where it never counts

    func testAReportFromAnAciWithNoConversationRecordsOnlyTheGuid() async throws {
        let setup = try await setup(meHasTheChat: false)

        let outcome = try await deliver(lock(true, at: 100), from: setup.mara, to: setup, guid: "stranger")

        XCTAssertEqual(outcome, .applied(.screenshotLockApplied))
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: "stranger"))
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM conversations"), 0, "a stranger's report made a request")
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM screenshot_lock_reports"), 0)
    }

    func testABlockedSenderRecordsOnlyTheGuid() async throws {
        let setup = try await setup()
        try setup.me.conversations.setBlocked(true, conversationID: setup.conversation)

        let outcome = try await deliver(lock(true, at: 100), from: setup.mara, to: setup, guid: "blocked")

        XCTAssertEqual(outcome, .droppedFromBlocked)
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: "blocked"))
        XCTAssertFalse(try flag(setup))
    }

    /// A report in a `typing` envelope is not a lock report: only its guid is recorded.
    func testAReportInATypingEnvelopeRecordsOnlyTheGuid() async throws {
        let setup = try await setup()

        let outcome = try await deliver(
            lock(true, at: 100), from: setup.mara, to: setup, envelopeType: TypingEnvelope.type, guid: "typing-lock"
        )

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: "typing-lock"))
        XCTAssertFalse(try flag(setup))
    }

    private func envelope(
        _ setup: Setup,
        type: String,
        sourceAci: String,
        groupId: String? = nil
    ) -> IncomingEnvelope {
        IncomingEnvelope(
            guid: "direct-\(type)-\(groupId ?? "none")", type: type, sourceAci: sourceAci, sourceDeviceId: 1,
            timestamp: 1, content: Data(), groupId: groupId
        )
    }

    /// Straight at the routing step (inside its transaction): the own aci, a `sync` / `call` / `typing` / `story`
    /// envelope and a group envelope never apply a report; the first falls through to ordinary routing, the group's is
    /// recorded guid-only (never an Unsupported group row).
    func testTheRoutingStepAppliesOnlyAPeersOneToOneReport() async throws {
        let setup = try await setup()
        let document = lock(true, at: 100)
        let processor = setup.me.processor

        let own = envelope(setup, type: "ciphertext", sourceAci: setup.me.aci)
        let ownResult = try await processor.screenshotLock(
            document, envelope: own, receivedAt: 1, context: NullContext()
        )
        XCTAssertNotNil(ownResult, "an own-aci report is settled")
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: own.guid), "the own aci's guid was not recorded")
        XCTAssertFalse(try flag(setup), "an own-aci report moved a peer's state")

        for type in ["sync", "call", "typing", "story"] {
            let result = try await processor.screenshotLock(
                document, envelope: envelope(setup, type: type, sourceAci: setup.mara.aci), receivedAt: 1,
                context: NullContext()
            )
            XCTAssertNil(result, "a `\(type)` envelope applied a lock report")
        }
        XCTAssertFalse(try flag(setup))

        let group = envelope(setup, type: "ciphertext", sourceAci: setup.mara.aci, groupId: UUID().uuidString)
        let settled = try await processor.settledBeforeRouting(
            document, envelope: group, receivedAt: 1, context: NullContext()
        )
        guard case .recordedOnly? = settled else {
            return XCTFail("a group report was routed: \(String(describing: settled))")
        }
        XCTAssertTrue(try setup.me.messages.isProcessed(guid: group.guid))
        XCTAssertFalse(try flag(setup), "a group report moved a 1:1 state")
        XCTAssertEqual(try count(setup, "SELECT COUNT(*) FROM messages"), 0, "a group report became a row")
    }
}
