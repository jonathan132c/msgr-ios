import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.26-IOS: rows can arrive before the off-main draft read. Hold the draft queue until the test releases it,
/// so editing during that window never loses the unsent text. All asynchronous assertions wait on a named signal.
@MainActor
final class ConversationDraftRestoreEditTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let savedDraft = "Unsent  notes \nand keys "
    private var directory: URL?
    private var messages: MessageStore?
    private var models: [ConversationModel] = []
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationDraftRestoreEditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        try messages.setDraft(Self.savedDraft, conversationID: ConversationFixture.conversationID)
        self.messages = messages
    }

    override func tearDown() async throws {
        models.forEach { $0.stop() }
        let drained = expectation(description: "all draft jobs finish before removing the database")
        DraftStoreQueue.run {} completion: { _ in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 5)
        models = []
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeModel() throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        models.append(model)
        return model
    }

    /// Only the detached draft worker waits; the database and main actor remain free to deliver the rows and edits.
    /// The timeout fails the test if the named release is missed, and defer releases the worker on every exit path.
    private func withDelayedRestore(
        _ body: @MainActor (ConversationModel, () -> Void) async throws -> Void
    ) async throws {
        let release = DispatchSemaphore(value: 0)
        DraftStoreQueue.run {
            release.wait(timeout: .now() + 10) == .success
        } completion: { released in
            XCTAssertTrue(released, "the test did not release the delayed draft read")
        }
        defer { release.signal() }
        let model = try makeModel()
        model.start()
        await waitUntil("rows arrive while the draft read is held", timeout: 5) {
            model.phase == .ready && model.rows.count == 4
        }
        XCTAssertFalse(model.isDraftLoaded, "the explicitly held draft read completed early")
        try await body(model) { release.signal() }
    }

    private func assertDraftSurvivesReopening(_ model: ConversationModel, expected: String?) async throws {
        model.screenDisappeared()
        let reopened = try makeModel()
        reopened.start()
        await waitUntil("the reopened conversation reads the saved draft", timeout: 5) {
            reopened.phase == .ready && reopened.isDraftLoaded
        }
        XCTAssertEqual(reopened.draft, expected ?? "")
        XCTAssertEqual(reopened.storedDraft, expected)
        XCTAssertEqual(try XCTUnwrap(messages).draft(conversationID: ConversationFixture.conversationID), expected)
    }

    private func verifyEditKeepsDelayedDraft(send: Bool, finishBeforeRestore: Bool) async throws {
        try await withDelayedRestore { model, release in
            model.quote(messageID: ConversationFixture.callMeID)
            model.beginEdit(messageID: ConversationFixture.replyID)
            XCTAssertEqual(model.editingMessageID, ConversationFixture.replyID)
            model.draft = "Edited message"
            if !finishBeforeRestore {
                release()
                await waitUntil("the draft read lands during the edit") { model.isDraftLoaded }
                XCTAssertEqual(model.draft, "Edited message", "the restore replaced the edit buffer")
                XCTAssertEqual(model.stashedComposer?.draft, Self.savedDraft)
            }
            if send {
                model.send()
                let sent = expectation(description: "the edit reaches messaging")
                messaging.fulfill(sent) {
                    $0.contains(.edit(messageID: ConversationFixture.replyID, body: "Edited message"))
                }
                await fulfillment(of: [sent], timeout: 1)
            } else {
                model.cancelEdit()
            }
            if finishBeforeRestore {
                release()
                await waitUntil("the draft read lands after the edit") { model.isDraftLoaded }
            }
            XCTAssertNil(model.editingMessageID)
            XCTAssertEqual(model.draft, Self.savedDraft)
            XCTAssertEqual(model.quote?.messageID, ConversationFixture.callMeID)
            try await assertDraftSurvivesReopening(model, expected: Self.savedDraft)
        }
    }

    func testCancelAfterDelayedRestoreKeepsTheStoredDraft() async throws {
        try await verifyEditKeepsDelayedDraft(send: false, finishBeforeRestore: false)
    }

    func testSendEditAfterDelayedRestoreKeepsTheStoredDraft() async throws {
        try await verifyEditKeepsDelayedDraft(send: true, finishBeforeRestore: false)
    }

    func testCancelBeforeDelayedRestoreKeepsTheStoredDraft() async throws {
        try await verifyEditKeepsDelayedDraft(send: false, finishBeforeRestore: true)
    }

    func testSendEditBeforeDelayedRestoreKeepsTheStoredDraft() async throws {
        try await verifyEditKeepsDelayedDraft(send: true, finishBeforeRestore: true)
    }

    func testBackingOutMidEditBeforeDelayedRestoreKeepsTheStoredDraft() async throws {
        try await withDelayedRestore { model, release in
            model.beginEdit(messageID: ConversationFixture.replyID)
            model.draft = "Edited message"
            model.screenDisappeared()
            release()
            await waitUntil("the draft read finishes after backing out") { model.isDraftLoaded }
            try await assertDraftSurvivesReopening(model, expected: Self.savedDraft)
        }
    }

    private func verifyTypedDraftWinsOverDelayedRestore(_ text: String) async throws {
        try await withDelayedRestore { model, release in
            model.draft = "New thought"
            model.draft = text
            model.beginEdit(messageID: ConversationFixture.replyID)
            release()
            await waitUntil("the draft read lands after typing and starting an edit") { model.isDraftLoaded }
            model.cancelEdit()
            XCTAssertEqual(model.draft, text, "the stored draft replaced the user's newer composer")
            try await assertDraftSurvivesReopening(model, expected: text.isEmpty ? nil : text)
        }
    }

    func testTextTypedBeforeEditingWinsOverDelayedRestore() async throws {
        try await verifyTypedDraftWinsOverDelayedRestore("New unsent text")
    }

    func testTextClearedBeforeEditingStaysClearedAfterDelayedRestore() async throws {
        try await verifyTypedDraftWinsOverDelayedRestore("")
    }
}
