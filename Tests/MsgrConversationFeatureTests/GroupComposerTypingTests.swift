import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-22.2-IOS AC2: the production `ConversationModel` opened on the seeded GROUP conversation (`GroupInfoFixture`),
/// over a recording messaging fake, the injected clock and the hand-released sleeper: continuous composing sends at
/// most one `started` per 10 s, and a `stopped` goes on send (no time passing) and, separately, after 5 s idle — every
/// one naming the group conversation, which the shell routes through the group send path (GroupTypingWiringTests).
@MainActor
final class GroupComposerTypingTests: XCTestCase {
    private var directory: URL?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(Date(timeIntervalSince1970: 1_800_000_000))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GroupComposerTypingTests-\(UUID().uuidString)", isDirectory: true)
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
        model?.stop()
        model = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the group conversation loads") { model.phase == .ready && model.isGroup }
        return model
    }

    /// `condition` is `@Sendable` (so nonisolated): the fake evaluates it on whatever executor the call arrives on.
    private func waitForCalls(
        _ description: String,
        _ condition: @escaping @Sendable ([RecordingMessaging.Call]) -> Bool
    ) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    private func assertEveryTypingNamesTheGroup(file: StaticString = #filePath, line: UInt = #line) {
        let targets = messaging.typingConversationIDs
        XCTAssertFalse(targets.isEmpty, file: file, line: line)
        XCTAssertEqual(Set(targets), [GroupInfoFixture.conversationID], file: file, line: line)
    }

    func testContinuousComposingSendsOneStartedPerTenSeconds() async throws {
        let model = try await started()

        model.draft = "M"
        await waitForCalls("the first started") { $0 == [.typing(.started)] }
        // Changes at 3, 6 and 9 s are inside the first started's 10 s; the change at 10 s is the next window's.
        for text in ["Me", "Mee", "Meet"] {
            clock.advance(seconds: 3)
            model.draft = text
        }
        clock.advance(seconds: 1)
        model.draft = "Meeti"

        await waitForCalls("the second started, 10 s after the first") {
            $0.filter { $0 == .typing(.started) }.count == 2
        }
        XCTAssertEqual(
            messaging.calls,
            [.typing(.started), .typing(.started)],
            "the changes inside the first 10 s sent more than one started"
        )
        assertEveryTypingNamesTheGroup()
    }

    func testSendingStopsTypingAtOnceWithoutTimePassing() async throws {
        let model = try await started()
        model.draft = "Thursday works"
        await waitForCalls("started") { $0 == [.typing(.started)] }

        model.send()

        await waitForCalls("stopped and the text") { calls in
            calls.contains(.typing(.stopped)) && calls.contains(.text(body: "Thursday works", quoteMessageID: nil))
        }
        // Neither the clock nor the idle sleeper moved: this stop is the send's, not the 5 s expiry's.
        XCTAssertEqual(messaging.calls.filter { $0 == .typing(.stopped) }.count, 1)
        assertEveryTypingNamesTheGroup()
    }

    func testFiveIdleSecondsStopTypingWithoutASend() async throws {
        let model = try await started()
        let parked = expectation(description: "the 5 s idle timer")
        sleeper.fulfill(parked, whenParked: .seconds(5))

        model.draft = "x"
        await fulfillment(of: [parked], timeout: 1)
        await waitForCalls("started") { $0 == [.typing(.started)] }
        clock.advance(seconds: 5)
        sleeper.release(.seconds(5))

        await waitForCalls("stopped by the idle timer") { $0 == [.typing(.started), .typing(.stopped)] }
        XCTAssertFalse(messaging.calls.contains(.text(body: "x", quoteMessageID: nil)), "a text was sent")
        assertEveryTypingNamesTheGroup()
    }
}
