import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Timers a test fires by hand: every `schedule` is recorded, and a test waits for the one it expects on the fake's own
/// signal (an expectation fulfilled by `schedule`), never on a sleep.
final class ManualExpiryTimers: ExpiryTimerScheduling, @unchecked Sendable {
    final class Timer: ExpiryTimer, @unchecked Sendable {
        let delay: TimeInterval
        private let lock = NSLock()
        private var fireBody: (@Sendable () -> Void)?
        private var cancelledFlag = false

        init(delay: TimeInterval, fire: @escaping @Sendable () -> Void) {
            self.delay = delay
            fireBody = fire
        }

        var isCancelled: Bool {
            lock.withLock { cancelledFlag }
        }

        func cancel() {
            lock.withLock {
                cancelledFlag = true
                fireBody = nil
            }
        }

        func fire() {
            let body = lock.withLock { fireBody }
            body?()
        }
    }

    private let lock = NSLock()
    private var scheduledTimers: [Timer] = []
    private var waiters: [(condition: (Timer) -> Bool, expectation: XCTestExpectation)] = []

    var scheduled: [Timer] {
        lock.withLock { scheduledTimers }
    }

    /// Fulfils `expectation` once a live timer satisfying `condition` is scheduled (now or later).
    func fulfill(_ expectation: XCTestExpectation, whenScheduled condition: @escaping (Timer) -> Bool) {
        let holds = lock.withLock {
            if scheduledTimers.contains(where: { !$0.isCancelled && condition($0) }) {
                return true
            }
            waiters.append((condition, expectation))
            return false
        }
        if holds {
            expectation.fulfill()
        }
    }

    func schedule(after delay: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> any ExpiryTimer {
        let timer = Timer(delay: delay, fire: fire)
        let ready = lock.withLock {
            scheduledTimers.append(timer)
            let ready = waiters.filter { $0.condition(timer) }.map(\.expectation)
            waiters.removeAll { $0.condition(timer) }
            return ready
        }
        ready.forEach { $0.fulfill() }
        return timer
    }
}

/// A clock moved by hand.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// MSGR-5.3-IOS: the expiry job over a real encrypted temp database, a hand-moved clock and hand-fired timers. AC3's
/// clock leg: a message expiring 1 s ahead is gone once the clock advanced 1 s and the armed timer fired.
@MainActor
final class ExpiryJobTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private var directory: URL?
    private var database: MsgrDatabase?
    private let clock = ManualClock(start)
    private let timers = ManualExpiryTimers()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExpiryJobTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDown() async throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func job() throws -> ExpiryJob {
        let database = try XCTUnwrap(database)
        let clock = clock
        return ExpiryJob(makeStore: { MessageStore(database: database) }, now: { clock.now }, timers: timers)
    }

    /// What `seedExpiringMessage` wrote.
    private struct Seeded {
        let expiring: String
        let survivor: String
        let conversation: String
    }

    /// An outgoing message in a 1 s chat, sent at `start` (so it expires at `start + 1 s`), and an older survivor.
    private func seedExpiringMessage() throws -> Seeded {
        let database = try XCTUnwrap(database)
        let conversations = ConversationStore(database: database)
        let conversation = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try conversations.insertMessage(NewMessage(
            id: "survivor",
            conversationID: conversation,
            timestamp: MessageStore.milliseconds(Self.start) - 5000,
            body: "previous"
        ))
        let messages = MessageStore(database: database)
        try messages.setLocalTimer(conversationID: conversation, seconds: 1, timestamp: 1)
        let expiring = try messages.insertOutgoing(
            conversationID: conversation,
            body: "secret",
            quote: nil,
            timestamp: MessageStore.milliseconds(Self.start)
        )
        return Seeded(expiring: expiring, survivor: "survivor", conversation: conversation)
    }

    private func exists(_ id: String) throws -> Bool {
        try XCTUnwrap(database).queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?)", arguments: [id]) ?? false
        }
    }

    private func waitForTimer(_ description: String, delay: TimeInterval) async {
        let expectation = expectation(description: description)
        timers.fulfill(expectation) { abs($0.delay - delay) < 0.001 }
        await fulfillment(of: [expectation], timeout: 2)
    }

    func testTheArmedTimerDeletesTheMessageOnceTheClockPassesItsExpiry() async throws {
        let seeded = try seedExpiringMessage()
        let job = try job()

        job.activate()
        await job.lastSweep?.value
        await waitForTimer("armed 1 s ahead", delay: 1)
        XCTAssertTrue(try exists(seeded.expiring), "nothing is due yet")
        XCTAssertEqual(job.armedFor, Self.start.addingTimeInterval(1))

        clock.advance(seconds: 1)
        let timer = try XCTUnwrap(timers.scheduled.last { !$0.isCancelled })
        let database = try XCTUnwrap(database)
        let conversation = seeded.conversation
        // Wait on the effect's own signal: the chat list's live observation showing the fallback preview.
        let fellBack = expectation(description: "the chat list preview fell back to the survivor")
        let stream = ConversationStore(database: database).chatList(ChatListQuery())
        let watcher = Task {
            for try await snapshot in stream {
                let preview = snapshot.entries.first { $0.id == conversation }?.latestBody
                if preview == "previous" {
                    fellBack.fulfill()
                    return
                }
            }
        }
        timer.fire()
        await fulfillment(of: [fellBack], timeout: 3)
        watcher.cancel()

        XCTAssertFalse(try exists(seeded.expiring), "the expired row is gone")
        XCTAssertTrue(try exists(seeded.survivor))
    }

    func testActivatingSweepsWhatAlreadyExpired() async throws {
        let seeded = try seedExpiringMessage()
        clock.advance(seconds: 5)
        let job = try job()

        job.activate()
        await job.lastSweep?.value

        XCTAssertFalse(try exists(seeded.expiring))
        XCTAssertTrue(try exists(seeded.survivor))
    }

    func testDeactivatingCancelsTheTimerAndAnInactiveJobNeverArms() async throws {
        _ = try seedExpiringMessage()
        let job = try job()
        job.activate()
        await job.lastSweep?.value
        await waitForTimer("armed", delay: 1)
        let armed = try XCTUnwrap(timers.scheduled.last)

        job.deactivate()

        XCTAssertTrue(armed.isCancelled)
        XCTAssertNil(job.armedFor)
        await job.sweep().value
        XCTAssertNil(job.armedFor, "a sweep while inactive armed a timer")
    }

    func testTheLaunchPurgeDeletesExpiredRowsBeforeAnyoneReads() throws {
        let seeded = try seedExpiringMessage()

        try ExpiryJob.purge(
            XCTUnwrap(database),
            attachmentFiles: NoAttachmentFiles(),
            now: Self.start.addingTimeInterval(1)
        )

        XCTAssertFalse(try exists(seeded.expiring))
        XCTAssertTrue(try exists(seeded.survivor))
    }
}
