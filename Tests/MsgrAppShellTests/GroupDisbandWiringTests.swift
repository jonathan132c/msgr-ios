import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrNotificationService
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Records what the remover asks the notification center to do (the real `UNUserNotificationCenter` cannot be
/// observed in a headless `swift test`).
final class RecordingGroupNotificationCenter: GroupNotificationCenter, @unchecked Sendable {
    private let lock = NSLock()
    private let delivered: [DeliveredBanner]
    private var pendingRemoved: [[String]] = []
    private var deliveredRemoved: [[String]] = []

    init(delivered: [DeliveredBanner]) {
        self.delivered = delivered
    }

    var removedPending: [[String]] {
        lock.withLock { pendingRemoved }
    }

    var removedDelivered: [[String]] {
        lock.withLock { deliveredRemoved }
    }

    func deliveredNotifications() async -> [DeliveredBanner] {
        delivered
    }

    func removeDelivered(identifiers: [String]) {
        lock.withLock { deliveredRemoved.append(identifiers) }
    }

    func removePending(identifiers: [String]) {
        lock.withLock { pendingRemoved.append(identifiers) }
    }
}

/// MSGR-33.15-IOS: the shell's halves of the wipe — the notification seam removes exactly the wiped messages'
/// delivered and pending notifications (the app's own banners by their request identifier, the extension's push
/// rewrites by their route), and the delivery stack's after-drain hook runs the pending disband confirmations on every
/// connect.
final class GroupDisbandWiringTests: XCTestCase {
    private let wiped = "aaaaaaaa-0000-4000-8000-000000000001"
    private let kept = "bbbbbbbb-0000-4000-8000-000000000002"

    func testTheRemoverTakesTheWipedMessagesNotificationsOnly() async {
        let date = Date(timeIntervalSince1970: 1)
        let center = RecordingGroupNotificationCenter(delivered: [
            DeliveredBanner(
                identifier: DeliveredBanner.appRequestIdentifier(messageID: wiped),
                date: date, fromPush: false, messageID: wiped
            ),
            DeliveredBanner(identifier: "push-rewrite", date: date, fromPush: true, messageID: wiped.uppercased()),
            DeliveredBanner(identifier: "other-chat", date: date, fromPush: true, messageID: kept),
            DeliveredBanner(identifier: "relay-alert", date: date, fromPush: true, messageID: nil),
        ])

        await GroupNotificationRemover(center: center).cancelNotifications(messageIDs: [wiped])

        let request = DeliveredBanner.appRequestIdentifier(messageID: wiped)
        XCTAssertEqual(center.removedPending, [[request]])
        XCTAssertEqual(center.removedDelivered, [[request, "push-rewrite"]])
    }

    func testNoMessagesRemoveNothing() async {
        let center = RecordingGroupNotificationCenter(delivered: [])

        await GroupNotificationRemover(center: center).cancelNotifications(messageIDs: [])

        XCTAssertTrue(center.removedPending.isEmpty)
        XCTAssertTrue(center.removedDelivered.isEmpty)
    }

    /// The hook the delivery coordinator runs after every connect's drain: the shell's own hook, then the pending
    /// disband confirmation (answered 404 here), which wipes the group.
    func testTheAfterDrainHookRetriesPendingDisbands() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent("msgr.sqlite"), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let groupID = UUID().uuidString.lowercased()
        let groups = GroupStore(database: database)
        try groups.save(GroupRecord(id: groupID, key: Data(repeating: 1, count: 32), revision: 1, name: "Tenants"))
        let messages = MessageStore(database: database)
        try messages.recordGroupDisbandPending(groupID, receivedAt: 1)
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "pw")
        )
        server.on("GET /v1/groups/\(groupID)", .json(404, "{}"))
        let wiper = GroupWiper(messages: messages, groups: groups, client: server.client)
        let ran = HookRecorder()

        await AppEnvironment.afterDrain({ await ran.record() }, retryingDisbandsWith: wiper)()
        await wiper.settle()

        let hookRuns = await ran.count
        XCTAssertEqual(hookRuns, 1, "the shell's own after-drain hook did not run")
        XCTAssertNil(try groups.group(id: groupID), "the pending disband was not confirmed")
        XCTAssertEqual(try messages.pendingGroupDisbands(), [])
    }
}

private actor HookRecorder {
    private(set) var count = 0

    func record() {
        count += 1
    }
}
