import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS AC1 over two real parties (LibSignalClient sessions, encrypted stores, stub servers): when this
/// device's lock state for a chat changes, the production `ScreenshotLockReporter` sends ONE `screenshotLock` to the
/// peer's devices — never a `sentSync`, never to this account's other device — and nothing when nothing changed.
final class ScreenshotLockSendTests: XCTestCase {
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
        let device2: MessagingParty
        let conversation: String
        let reporter: ScreenshotLockReporter
    }

    private static func devices(_ ids: [Int]) -> RouteResponse {
        let rows = ids.map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        return .json(200, #"{"devices":[\#(rows.joined(separator: ","))]}"#)
    }

    /// Alice (this device) with an own second device registered (so an own-device send would be visible), and Bob.
    private func pair() async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let device2 = try MessagingFixture.party(
            "alice-2", in: root, aci: alice.aci, deviceId: 2, identity: alice.party.identity
        )
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let upload2 = try await MessagingFixture.publish(device2)
        try alice.server.on(
            "GET /v1/keys/\(alice.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        alice.server.on("GET /v1/devices", Self.devices([1, 2]))
        alice.server.on(alice.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let (messages, sender) = (alice.messages, alice.sender)
        let reporter = ScreenshotLockReporter(makeStore: { messages }, makeSender: { sender })
        return Pair(alice: alice, bob: bob, device2: device2, conversation: conversation, reporter: reporter)
    }

    private func locks(_ pair: Pair) throws -> [(locked: Bool, timestamp: Int64)] {
        try ScreenshotLockFixture.locks(ScreenshotLockFixture.documents(sentBy: pair.alice, to: pair.bob))
    }

    private func assertNothingWentToOwnDevices(_ pair: Pair, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(
            pair.alice.server.requests(pair.alice.putMessages(to: pair.alice.aci)).count, 0,
            "a lock state went to this account's own devices", file: file, line: line
        )
        XCTAssertEqual(
            pair.alice.server.requests("GET /v1/devices").count, 0,
            "a lock report looked up the own-device list (a sentSync)", file: file, line: line
        )
    }

    // MARK: - AC1

    func testBecomingLockedSendsExactlyOneLockedTrueToThePeersDevicesOnly() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.setPeerRequirement(true, of: pair.bob, in: pair.alice)
        try ScreenshotLockFixture.setBlockScreenshots(true, in: pair.alice)
        await pair.reporter.pass()
        XCTAssertEqual(try pair.alice.batches(to: pair.bob.aci).count, 0, "an unlocked chat reported")

        try ScreenshotLockFixture.setBlockScreenshots(false, in: pair.alice)
        await pair.reporter.pass()

        let batches = try pair.alice.batches(to: pair.bob.aci)
        XCTAssertEqual(batches.count, 1, "exactly one PUT to the peer")
        XCTAssertEqual(batches.first?.messages.map(\.destinationDeviceId), [1])
        let sent = try locks(pair)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.locked, true)
        XCTAssertEqual(sent.first?.timestamp, batches.first?.timestamp)
        assertNothingWentToOwnDevices(pair)
    }

    func testUnlockingSendsOneLockedFalseWithALaterTimestamp() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        await pair.reporter.pass()

        try ScreenshotLockFixture.setBlockScreenshots(true, in: pair.alice) // the Privacy row's write
        await pair.reporter.pass()

        let sent = try locks(pair)
        XCTAssertEqual(sent.map(\.locked), [true, false])
        XCTAssertLessThan(sent[0].timestamp, sent[1].timestamp, "the receiver's newest-wins rule needs a later one")
        assertNothingWentToOwnDevices(pair)
    }

    func testReEvaluatingWithNoChangeSendsNothing() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        await pair.reporter.pass()

        await pair.reporter.pass()
        await pair.reporter.pass()
        await pair.reporter.activate()
        await pair.reporter.deactivate()
        await pair.reporter.pass()

        XCTAssertEqual(try locks(pair).count, 1, "an unchanged state was sent again")
        let pending = try pair.alice.messages.pendingScreenshotLockReports()
        XCTAssertEqual(pending, [])
    }

    /// A chat already locked at the first evaluation after install (no last-sent state) reports `locked: true`,
    /// through the production observation, not a direct call.
    func testAChatAlreadyLockedAtFirstEvaluationReportsOnce() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        let arrived = expectation(description: "the first evaluation's report reaches the relay")
        pair.alice.server.hold(pair.alice.putMessages(to: pair.bob.aci)) { arrived.fulfill() }

        await pair.reporter.activate()
        await fulfillment(of: [arrived], timeout: 10)
        pair.alice.server.release(pair.alice.putMessages(to: pair.bob.aci))
        await pair.reporter.pass() // waits for the pass the observation started
        await pair.reporter.deactivate()

        let sent = try locks(pair)
        XCTAssertEqual(sent.map(\.locked), [true])
        assertNothingWentToOwnDevices(pair)
    }

    /// The contrast: an unlocked chat at the first evaluation sends nothing — a chat with no last-sent state counts as
    /// "not locked", so installing never tells every contact "unlocked".
    func testAnUnlockedChatAtFirstEvaluationSendsNothing() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(false, in: pair.alice, peer: pair.bob)

        await pair.reporter.activate()
        await pair.reporter.pass()
        await pair.reporter.deactivate()

        XCTAssertEqual(try pair.alice.batches(to: pair.bob.aci).count, 0)
    }

    /// Two triggers that overlap still send ONE report: the second waits for the pass in flight.
    func testConcurrentPassesSendExactlyOne() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        let route = pair.alice.putMessages(to: pair.bob.aci)
        let arrived = expectation(description: "the first pass's report is parked at the relay")
        pair.alice.server.hold(route) { arrived.fulfill() }
        let reporter = pair.reporter

        let first = Task { await reporter.pass() }
        await fulfillment(of: [arrived], timeout: 10)
        let second = Task { await reporter.pass() }
        await Task.yield()
        pair.alice.server.release(route)
        await first.value
        await second.value

        XCTAssertEqual(try pair.alice.batches(to: pair.bob.aci).count, 1, "two overlapping passes both sent")
    }

    /// A refused report is not recorded: it stays pending and the next pass sends it, once.
    func testAFailedReportStaysPendingAndIsRetried() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        let route = pair.alice.putMessages(to: pair.bob.aci)
        pair.alice.server.replace(route, .json(500, "{}"))

        await pair.reporter.pass()

        XCTAssertEqual(try pair.alice.messages.pendingScreenshotLockReports().count, 1, "a failed report was recorded")
        pair.alice.server.replace(route, ProtocolFixture.accepted)
        await pair.reporter.pass()
        await pair.reporter.pass()

        XCTAssertEqual(try pair.alice.messages.pendingScreenshotLockReports(), [])
        XCTAssertEqual(pair.alice.server.requests(route).count, 2, "one failed attempt, one retry, nothing more")
    }

    /// A report names no one but the peer: a pending request or a blocked chat is never told anything.
    func testABlockedChatIsNeverTold() async throws {
        let pair = try await pair()
        try ScreenshotLockFixture.lock(true, in: pair.alice, peer: pair.bob)
        try pair.alice.conversations.setBlocked(true, conversationID: pair.conversation)

        await pair.reporter.pass()

        XCTAssertEqual(pair.alice.server.requests(pair.alice.putMessages(to: pair.bob.aci)).count, 0)
    }
}
