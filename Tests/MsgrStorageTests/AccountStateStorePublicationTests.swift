import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS: the producer-side queue (`AccountStateStore`) over real encrypted temp databases — Delete for me
/// queues one account-scoped deletion, a first look claims nothing, a local folder / privacy change queues once, an
/// applied change is never echoed, per-device settings and expiry queue nothing, and a member absent here stays shared.
final class AccountStateStorePublicationTests: AccountStateStorageTestCase {
    func testDeleteForMeQueuesOneAccountDeleteNamingItsTarget() throws {
        let phone = try device("phone")
        let queue = AccountStateStore(database: phone.database)

        try phone.messages.deleteForMe(messageID: phone.outgoing)
        try phone.messages.deleteForMe(messageID: phone.incoming)

        let pending = try queue.pendingPublications(now: 1000)
        guard pending.count == 2,
              case let .delete(firstID, firstTimestamp, firstAuthor) = pending[0],
              case let .delete(secondID, secondTimestamp, secondAuthor) = pending[1]
        else { return XCTFail("unexpected \(pending)") }
        XCTAssertEqual(firstTimestamp, 200)
        XCTAssertNil(firstAuthor, "this account's own message is named by the account's aci at send time")
        XCTAssertEqual(secondTimestamp, 100)
        XCTAssertEqual(secondAuthor, Self.peer)
        try queue.complete(outboxID: firstID)
        try queue.complete(outboxID: secondID)
        XCTAssertEqual(try queue.pendingPublications(now: 1001), [])
    }

    func testTheFirstLookStampsWithoutQueuingThenALocalFolderChangeQueuesOnce() throws {
        let phone = try device("phone")
        let queue = AccountStateStore(database: phone.database)
        XCTAssertEqual(try queue.pendingPublications(now: 1000), [], "a first look claimed this device's state")

        let folder = try phone.conversations.createFolder(name: "Work")
        try phone.conversations.assign(conversationID: phone.conversation, toFolder: folder.id)

        let pending = try queue.pendingPublications(now: 2000)
        guard case let .folders(id, folders, timestamp) = try XCTUnwrap(pending.first), pending.count == 1 else {
            return XCTFail("unexpected \(pending)")
        }
        XCTAssertEqual(timestamp, 2000)
        XCTAssertEqual(
            folders,
            [SyncedFolder(id: folder.id, name: "Work", memberAcis: [Self.peer], memberGroupIds: [])]
        )
        XCTAssertEqual(try queue.pendingPublications(now: 3000).count, 1, "an unchanged state queued again")
        try queue.complete(outboxID: id)
        XCTAssertEqual(try queue.pendingPublications(now: 4000), [])
    }

    func testAnAppliedChangeIsNeverEchoedBack() throws {
        let phone = try device("phone")
        let queue = AccountStateStore(database: phone.database)
        XCTAssertEqual(try queue.pendingPublications(now: 1000), [])

        try sync(
            .folders(
                [SyncedFolder(id: Self.folderID, name: "Work", memberAcis: [Self.peer], memberGroupIds: [])],
                timestamp: 1500
            ),
            on: phone
        )
        try sync(
            .privacy(
                SyncedPrivacy(
                    readReceipts: false,
                    typingIndicators: false,
                    linkPreviews: false,
                    defaultTimerSeconds: 0
                ),
                timestamp: 1500
            ),
            on: phone
        )

        XCTAssertEqual(try queue.pendingPublications(now: 2000), [], "a change from another device was echoed")
    }

    func testPerDeviceSettingsAndExpiryQueueNothing() throws {
        let phone = try device("phone")
        let queue = AccountStateStore(database: phone.database)
        let preferences = PreferencesStore(database: phone.database)
        XCTAssertEqual(try queue.pendingPublications(now: 1000), [])

        var local = try preferences.read()
        local.appLock = true
        local.blockScreenshots = false
        local.alwaysRelayCalls = true
        try preferences.write(local)
        try phone.messages.setLocalTimer(conversationID: phone.conversation, seconds: 60, timestamp: 1100)
        _ = try phone.messages.deleteExpired(now: Date(timeIntervalSince1970: 10000))

        XCTAssertEqual(try queue.pendingPublications(now: 2000), [], "a per-device setting or an expiry was queued")

        local.readReceipts = false
        try preferences.write(local)
        let pending = try queue.pendingPublications(now: 3000)
        guard case let .privacy(_, privacy, _) = try XCTUnwrap(pending.first), pending.count == 1 else {
            return XCTFail("unexpected \(pending)")
        }
        XCTAssertFalse(privacy.readReceipts)
    }

    func testAFolderMemberThisDeviceDoesNotHoldStaysInTheSharedList() throws {
        let phone = try device("phone")
        let queue = AccountStateStore(database: phone.database)
        let absent = "9d8c7b6a-5f4e-4d3c-8b2a-1f0e9d8c7b6a"
        try sync(
            .folders(
                [SyncedFolder(id: Self.folderID, name: "Work", memberAcis: [absent], memberGroupIds: [])],
                timestamp: 900
            ),
            on: phone
        )

        try phone.conversations.assign(conversationID: phone.conversation, toFolder: Self.folderID)

        let pending = try queue.pendingPublications(now: 2000)
        guard case let .folders(_, folders, _) = try XCTUnwrap(pending.first) else {
            return XCTFail("unexpected \(pending)")
        }
        XCTAssertEqual(folders.first?.memberAcis, [Self.peer, absent].sorted(), "an absent chat was unfiled elsewhere")
    }
}
