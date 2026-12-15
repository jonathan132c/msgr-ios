import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS: lock feedback as storage keeps it — the newest report per peer DEVICE, the chat's "peer reports a
/// lock" flag over all its devices, the survival of both across a relaunch of the encrypted database, and what the
/// sender is owed (`pendingScreenshotLockReports`: direct, accepted, unblocked chats whose state differs from the last
/// one sent, a never-reported chat counting as "not locked").
final class MessageStoreScreenshotLockTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let groupID = "00000000-0000-4000-8000-0000000000aa"

    private var directory: URL?
    private var database: MsgrDatabase?
    private let keychain = InMemoryKeychain()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: keychain)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func direct() throws -> String {
        try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)
    }

    @discardableResult
    private func report(
        _ locked: Bool,
        at timestamp: Int64,
        device: UInt32 = 1,
        guid: String? = nil,
        from peer: String = MessageStoreScreenshotLockTests.peer,
        in store: MessageStore
    ) throws -> IncomingApplyOutcome {
        try store.applyScreenshotLockReport(
            peerAci: peer, deviceId: device, locked: locked, timestamp: timestamp,
            guid: guid ?? "g-\(device)-\(timestamp)-\(locked)", receivedAt: 1
        )
    }

    private func setBlockScreenshots(_ on: Bool) throws {
        let preferences = try PreferencesStore(database: XCTUnwrap(database))
        var current = try preferences.read()
        current.blockScreenshots = on
        try preferences.write(current)
    }

    private func rows(_ database: MsgrDatabase) throws -> [[Int64]] {
        try database.queue.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT device_id, locked, timestamp FROM screenshot_lock_reports ORDER BY device_id"
            ).map { [$0["device_id"], $0["locked"], $0["timestamp"]] }
        }
    }

    // MARK: - Receive

    func testAnOlderOrEqualReportFromADeviceChangesNothing() throws {
        let id = try direct()
        let store = try store()

        XCTAssertEqual(try report(true, at: 10, in: store), .screenshotLockApplied)
        for stale in [(false, 5), (false, 10), (true, 4)] as [(Bool, Int64)] {
            XCTAssertEqual(try report(stale.0, at: stale.1, in: store), .screenshotLockApplied)
        }

        XCTAssertTrue(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 1, 10]], "a stale report moved the stored row")
        for guid in ["g-1-10-true", "g-1-5-false", "g-1-10-false", "g-1-4-true"] {
            XCTAssertTrue(try store.isProcessed(guid: guid), guid)
        }
    }

    func testANewerReportReplacesThatDevicesState() throws {
        let id = try direct()
        let store = try store()
        try report(true, at: 10, in: store)

        try report(false, at: 11, in: store)

        XCTAssertFalse(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 0, 11]])
    }

    /// The flag holds until EVERY device's newest report is false: one device's `false` never clears another's `true`.
    func testTheFlagHoldsWhileAnyDeviceIsLocked() throws {
        let id = try direct()
        let store = try store()

        try report(true, at: 10, device: 1, in: store)
        try report(false, at: 20, device: 2, in: store)
        XCTAssertTrue(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertTrue(try store.snapshot(conversationID: id).peerReportsScreenshotLock)

        try report(false, at: 11, device: 1, in: store)
        XCTAssertFalse(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertFalse(try store.snapshot(conversationID: id).peerReportsScreenshotLock)

        try report(true, at: 21, device: 2, in: store)
        XCTAssertTrue(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertTrue(try store.snapshot(conversationID: id).peerReportsScreenshotLock)
        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 0, 11], [2, 1, 21]])
    }

    func testADuplicateGuidIsReportedAsADuplicateAndChangesNothing() throws {
        let id = try direct()
        let store = try store()
        XCTAssertEqual(try report(true, at: 10, guid: "same", in: store), .screenshotLockApplied)

        XCTAssertEqual(try report(false, at: 99, guid: "same", in: store), .duplicate)

        XCTAssertTrue(try store.peerReportsScreenshotLock(conversationID: id))
    }

    func testAReportWritesNoRowUnreadOrConversation() throws {
        let id = try direct()
        let store = try store()
        let before = try store.snapshot(conversationID: id)

        try report(true, at: 10, in: store)

        let after = try store.snapshot(conversationID: id)
        XCTAssertEqual(after.messages.count, before.messages.count)
        XCTAssertEqual(after.requestState, .accepted)
        try XCTUnwrap(database).queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM conversations"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT unread_count FROM conversations"), 0)
        }
    }

    func testAReportFromAnAciWithNoConversationRecordsOnlyTheGuid() throws {
        let store = try store()

        XCTAssertEqual(try report(true, at: 10, guid: "stranger", in: store), .screenshotLockApplied)
        XCTAssertEqual(
            try store.applyScreenshotLockReport(
                peerAci: "not-a-uuid", deviceId: 1, locked: true, timestamp: 11, guid: "junk", receivedAt: 1
            ),
            .screenshotLockApplied
        )

        XCTAssertTrue(try store.isProcessed(guid: "stranger"))
        XCTAssertTrue(try store.isProcessed(guid: "junk"))
        XCTAssertEqual(try rows(XCTUnwrap(database)), [])
        try XCTUnwrap(database).queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM conversations"), 0, "a stranger made a chat")
        }
    }

    // MARK: - Forgetting a removed device (MSGR-11.268-IOS)

    func testForgettingADeviceDropsOnlyThatDevicesRow() throws {
        _ = try direct()
        let store = try store()
        try report(true, at: 10, device: 1, in: store)
        try report(false, at: 20, device: 2, in: store)
        let otherAci = "0b9a7c3d-1e2f-4a5b-8c6d-7e8f9a0b1c2d"
        _ = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: otherAci)
        try report(true, at: 30, from: otherAci, in: store)

        try store.forgetScreenshotLockReport(peerAci: Self.peer, deviceId: 1)

        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 1, 30], [2, 0, 20]], "bob's device 1 row, nothing else")
        // Forgetting the same device id of another chat's peer leaves bob's rows.
        try store.forgetScreenshotLockReport(peerAci: otherAci, deviceId: 2)
        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 1, 30], [2, 0, 20]])
    }

    func testForgettingIsANoOpForAnUnknownAciOrDevice() throws {
        _ = try direct()
        let store = try store()
        try report(true, at: 10, device: 1, in: store)

        try store.forgetScreenshotLockReport(peerAci: "not-a-uuid", deviceId: 1)
        try store.forgetScreenshotLockReport(peerAci: "0b9a7c3d-1e2f-4a5b-8c6d-7e8f9a0b1c2d", deviceId: 1)
        try store.forgetScreenshotLockReport(peerAci: Self.peer, deviceId: 9)

        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 1, 10]])
    }

    /// The aci is normalized like the writer's, and a report after forgetting still follows newest-wins.
    func testForgettingAnUppercasedAciThenAReportStillFollowsNewestWins() throws {
        let id = try direct()
        let store = try store()
        try report(true, at: 10, in: store)

        try store.forgetScreenshotLockReport(peerAci: Self.peer.uppercased(), deviceId: 1)
        XCTAssertFalse(try store.peerReportsScreenshotLock(conversationID: id))

        try report(true, at: 5, in: store)
        try report(false, at: 5, in: store)
        try report(false, at: 4, in: store)

        XCTAssertTrue(try store.peerReportsScreenshotLock(conversationID: id))
        XCTAssertEqual(try rows(XCTUnwrap(database)), [[1, 1, 5]], "an equal or older report moved the new row")
    }

    // MARK: - Relaunch

    /// Nothing time-based clears a report and a relaunch keeps it: the same file and key read back the same rows.
    func testThePerDeviceStateSurvivesARelaunchOfTheEncryptedDatabase() throws {
        let id = try direct()
        let store = try store()
        try report(true, at: 10, device: 1, in: store)
        try report(false, at: 20, device: 2, in: store)
        try XCTUnwrap(database).close()

        let reopened = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: keychain
        )
        database = reopened
        let again = MessageStore(database: reopened)

        XCTAssertEqual(try rows(reopened), [[1, 1, 10], [2, 0, 20]])
        XCTAssertTrue(try again.peerReportsScreenshotLock(conversationID: id))
        XCTAssertTrue(try again.snapshot(conversationID: id).peerReportsScreenshotLock)
        // The next report after the relaunch still follows the newest-wins rule.
        try report(false, at: 5, device: 1, in: again)
        XCTAssertTrue(try again.peerReportsScreenshotLock(conversationID: id))
        try report(false, at: 30, device: 1, in: again)
        XCTAssertFalse(try again.peerReportsScreenshotLock(conversationID: id))
    }

    // MARK: - What the sender owes

    private func lockThisDevice(_ store: MessageStore) throws {
        try setBlockScreenshots(false)
        try store.applyScreenshotPolicy(peerAci: Self.peer, on: true, timestamp: 1, guid: "policy", receivedAt: 1)
    }

    func testAChatNeverReportedCountsAsNotLockedSoOnlyALockedChatIsOwed() throws {
        let id = try direct()
        let store = try store()
        try setBlockScreenshots(true)
        XCTAssertEqual(try store.pendingScreenshotLockReports(), [], "an unlocked chat reported at first evaluation")

        try lockThisDevice(store)

        XCTAssertEqual(
            try store.pendingScreenshotLockReports(),
            [ScreenshotLockReport(conversationID: id, peerAci: Self.peer, locked: true, lastSentAt: 0)]
        )
    }

    func testARecordedSendClearsTheDebtUntilTheStateChanges() throws {
        let id = try direct()
        let store = try store()
        try lockThisDevice(store)

        try store.recordScreenshotLockSent(conversationID: id, locked: true, timestamp: 100)
        XCTAssertEqual(try store.pendingScreenshotLockReports(), [])

        try setBlockScreenshots(true) // unlocks: the peer is owed a `false`, later than the last report.
        XCTAssertEqual(
            try store.pendingScreenshotLockReports(),
            [ScreenshotLockReport(conversationID: id, peerAci: Self.peer, locked: false, lastSentAt: 100)]
        )
        try store.recordScreenshotLockSent(conversationID: id, locked: false, timestamp: 101)
        XCTAssertEqual(try store.pendingScreenshotLockReports(), [])
    }

    func testARecordedSendNeverMovesBackward() throws {
        let id = try direct()
        let store = try store()
        try store.recordScreenshotLockSent(conversationID: id, locked: true, timestamp: 100)

        try store.recordScreenshotLockSent(conversationID: id, locked: false, timestamp: 90)
        try store.recordScreenshotLockSent(conversationID: id, locked: false, timestamp: 100)

        try XCTUnwrap(database).queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT locked, timestamp FROM screenshot_lock_sent"))
            XCTAssertEqual(row["locked"] as Bool?, true)
            XCTAssertEqual(row["timestamp"] as Int64?, 100)
        }
    }

    /// Only an accepted, unblocked DIRECT chat is ever reported: never a group, Note to Self, a request or a block.
    func testOnlyAnAcceptedUnblockedDirectChatIsOwedAReport() throws {
        let id = try direct()
        let store = try store()
        let conversations = try ConversationStore(database: XCTUnwrap(database))
        try lockThisDevice(store)
        // A locked group (the admin's flag with Block screenshots off) and a locked-looking Note to Self.
        _ = try GroupStore(database: XCTUnwrap(database)).save(
            GroupRecord(id: Self.groupID, key: nil, revision: 1, name: "Tenants", blockScreenshotters: true)
        )
        try conversations.ensureNoteToSelf()
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET peer_screenshot_requirement = 1 WHERE kind = 'noteToSelf'")
        }
        XCTAssertEqual(try store.pendingScreenshotLockReports().map(\.conversationID), [id])

        try conversations.setBlocked(true, conversationID: id)
        XCTAssertEqual(try store.pendingScreenshotLockReports(), [], "a blocked chat was reported")
        try conversations.setBlocked(false, conversationID: id)
        XCTAssertEqual(try store.pendingScreenshotLockReports().map(\.conversationID), [id])

        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE conversations SET request_state = 'pending' WHERE id = ?", arguments: [id])
        }
        XCTAssertEqual(try store.pendingScreenshotLockReports(), [], "a pending request was reported")
    }

    func testTheUpdatesStreamStartsWithTheFirstEvaluationAndFollowsTheState() async throws {
        let id = try direct()
        let store = try store()
        try lockThisDevice(store)
        var iterator = store.screenshotLockReportUpdates().makeAsyncIterator()

        let first = await iterator.next()
        XCTAssertEqual(first?.map(\.conversationID), [id])

        try store.recordScreenshotLockSent(conversationID: id, locked: true, timestamp: 5)
        let second = await iterator.next()
        XCTAssertEqual(second, [], "recording the send did not re-evaluate")
    }
}
