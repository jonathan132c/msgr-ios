import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-11.167-IOS: `RecordingMessaging`'s in-flight boundary for a `stopped`. While held, every stop that `pass`es
/// stays suspended until `release()` — the boundary a test holds open, never a sleep; otherwise it passes at once.
final class TypingStopGate: @unchecked Sendable {
    private let lock = NSLock()
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func hold() {
        lock.withLock { holding = true }
    }

    /// Lets every held stop return (resumed outside the lock) and stops holding later ones.
    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer {
                holding = false
                held.removeAll()
            }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func pass() async {
        guard lock.withLock({ holding }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let parked = lock.withLock { () -> Bool in
                guard holding else { return false }
                held.append(continuation)
                return true
            }
            if !parked {
                continuation.resume()
            }
        }
    }
}

/// MSGR-11.167-IOS: a send's typing `stopped` is best effort and never on the text's critical path. The production
/// `ConversationModel`, opened on the seeded GROUP conversation (whose stop the shell routes through the whole group
/// send path, LiveConversationMessaging), hands the text to `sendText` while that stop is still in flight — the fake
/// holds every stop open until the test releases it, so nothing here waits on time.
@MainActor
final class ConversationSendOrderingTests: XCTestCase {
    private var directory: URL?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(Date(timeIntervalSince1970: 1_800_000_000))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationSendOrderingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        try GroupInfoFixture.seed(
            groups: GroupStore(database: database),
            conversations: ConversationStore(database: database),
            now: clock.now
        )
        let messages = MessageStore(database: database)
        let clock = clock
        model = ConversationModel(
            conversationID: GroupInfoFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            groups: FixtureGroupManaging(),
            now: { clock.now },
            sleep: sleeper.sleeper
        )
    }

    override func tearDown() async throws {
        messaging.typingStops.release()
        model?.stop()
        model = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func waitForCalls(
        _ description: String,
        _ condition: @escaping @Sendable ([RecordingMessaging.Call]) -> Bool
    ) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    func testAGroupTextIsSentWhileItsTypingStopIsStillInFlight() async throws {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the group conversation loads") { model.phase == .ready && model.isGroup }
        model.draft = "Thursday works"
        await waitForCalls("started") { $0 == [.typing(.started)] }
        messaging.typingStops.hold()

        model.send()

        await waitForCalls("the send's stop reached the seam") { $0.contains(.typing(.stopped)) }
        await waitForCalls("the text, with the stop still held") { calls in
            calls.contains(.text(body: "Thursday works", quoteMessageID: nil))
        }
        XCTAssertEqual(messaging.calls.filter { $0 == .typing(.stopped) }.count, 1)
        XCTAssertEqual(Set(messaging.typingConversationIDs), [GroupInfoFixture.conversationID])
        XCTAssertFalse(model.sendFailed)
    }
}
