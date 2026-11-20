import Foundation
@testable import MsgrAppShell
import MsgrSecurity
@testable import MsgrStorage
import XCTest

@MainActor
final class StoryExpiryJobTests: XCTestCase {
    func testNearestTimerDeletesAtExactBoundaryWithoutManualSweep() async throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let clock = TestClock(Date(timeIntervalSince1970: Double(StoryExpiryFixture.now) / 1000))
        let now: @Sendable () -> Int64 = { Int64(clock.now.timeIntervalSince1970 * 1000) }
        let timers = ManualExpiryTimers()
        let job = StoryExpiryJob(makeStore: { fixture.store }, now: now, timers: timers)
        defer { job.deactivate() }
        try fixture.insert(age: 86_399_000, guid: "soon")
        job.activate()
        let scheduled = expectation(description: "nearest story expiry scheduled one second ahead")
        timers.fulfill(scheduled) { abs($0.delay - 1) < 0.001 }
        await fulfillment(of: [scheduled], timeout: 3)
        await job.lastSweep?.value
        XCTAssertEqual(try fixture.store.records().count, 1)
        let deleted = expectation(description: "timer committed deletion and observation emitted empty")
        let stream = fixture.store.updates()
        let watcher = Task {
            for try await rows in stream where rows.isEmpty {
                deleted.fulfill(); return
            }
        }
        defer { watcher.cancel() }
        clock.advance(seconds: 1)
        let timer = try XCTUnwrap(timers.scheduled.last { !$0.isCancelled })
        timer.fire()
        await fulfillment(of: [deleted], timeout: 3)
        await job.lastSweep?.value
        XCTAssertTrue(try fixture.store.records().isEmpty)
    }

    func testEarlierInsertReschedulesAndDeactivateCancelsWithoutDeleting() async throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let timers = ManualExpiryTimers()
        let job = StoryExpiryJob(makeStore: { fixture.store }, now: { StoryExpiryFixture.now }, timers: timers)
        try fixture.insert(age: 86_390_000, guid: "ten-seconds")
        job.activate()
        let initial = expectation(description: "initial expiry scheduled")
        timers.fulfill(initial) { abs($0.delay - 10) < 0.001 }
        await fulfillment(of: [initial], timeout: 3)
        let first = try XCTUnwrap(timers.scheduled.last { !$0.isCancelled })
        try fixture.insert(age: 86_399_000, guid: "one-second")
        let earlier = expectation(description: "earlier insertion rescheduled expiry")
        timers.fulfill(earlier) { abs($0.delay - 1) < 0.001 }
        await fulfillment(of: [earlier], timeout: 3)
        XCTAssertTrue(first.isCancelled)
        let armed = try XCTUnwrap(timers.scheduled.last { !$0.isCancelled })
        job.deactivate()
        await job.lastSweep?.value
        XCTAssertTrue(armed.isCancelled)
        XCTAssertNil(job.armedFor)
        XCTAssertEqual(try fixture.store.records().count, 2)
    }

    func testColdLaunchPurgeDeletesBeforeFirstRead() throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        try fixture.insert(age: 86_399_000, guid: "launch")
        StoryExpiryJob.purge(fixture.database, attachmentFiles: NoAttachmentFiles(), now: StoryExpiryFixture.now + 1000)
        XCTAssertTrue(try fixture.store.records().isEmpty)
    }

    func testFailedStoreOpenRetriesObservationOnNextActivation() async throws {
        let fixture = try StoryExpiryFixture.make()
        defer { fixture.close() }
        let access = StoryStoreAccess()
        let failed = expectation(description: "initial sweep and observation both fail to open the store")
        failed.expectedFulfillmentCount = 2
        let timers = ManualExpiryTimers()
        let job = StoryExpiryJob(makeStore: {
            guard access.isReadable else {
                failed.fulfill()
                throw MsgrStorageError.readFailed
            }
            return fixture.store
        }, now: { StoryExpiryFixture.now }, timers: timers)
        defer { job.deactivate() }

        job.activate()
        let failedObservation = job.observation
        await fulfillment(of: [failed], timeout: 3)
        await failedObservation?.value
        await job.lastSweep?.value
        XCTAssertNil(job.observation, "a completed failed open must not prevent the next observation")

        access.allowReads()
        try fixture.insert(age: 86_390_000, guid: "recovered")
        job.activate()
        let recovered = expectation(description: "reopened observation schedules the surviving story")
        timers.fulfill(recovered) { abs($0.delay - 10) < 0.001 }
        await fulfillment(of: [recovered], timeout: 3)
        await job.lastSweep?.value

        try fixture.insert(age: 86_399_000, guid: "earlier-after-recovery")
        let rescheduled = expectation(description: "recovered observation stays live for an earlier insertion")
        timers.fulfill(rescheduled) { abs($0.delay - 1) < 0.001 }
        await fulfillment(of: [rescheduled], timeout: 3)
        XCTAssertEqual(job.armedFor, StoryExpiryFixture.now + 1000)
    }
}

private final class StoryStoreAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var readable = false
    var isReadable: Bool {
        lock.withLock { readable }
    }

    func allowReads() {
        lock.withLock { readable = true }
    }
}

struct StoryExpiryFixture: Sendable {
    static let now: Int64 = 1_767_312_000_000
    static let author = "00000000-0000-4000-8000-000000000011"
    let root: URL
    let database: MsgrDatabase
    let store: StoryStore

    static func make() throws -> StoryExpiryFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: author)
        return StoryExpiryFixture(root: root, database: database, store: StoryStore(database: database, now: { now }))
    }

    func insert(age: Int64, guid: String) throws {
        let result = try store.receive(
            NewStory(
                timestamp: Self.now - age,
                body: "story",
                background: "#3E6B14",
                font: "body"
            ),
            authorAci: Self.author,
            guid: guid,
            receivedAt: Self.now
        )
        XCTAssertNil(result)
    }

    func close() {
        try? database.close()
        try? FileManager.default.removeItem(at: root)
    }
}
