import Foundation
import MsgrChatsFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-22.4-IOS: `ChatListModel` over the seeded Main artboard and a scripted typing seam. The rows carry typing
/// exactly while their conversation's entry is non-empty — time, badge and preview data untouched, the preview (and
/// Draft) back once it clears — never for a muted or blocked chat or Note to Self, and for every conversation at once
/// (no cap). Every wait is on the model's own observed change, bounded at 1 s.
@MainActor
final class ChatListModelTypingTests: XCTestCase {
    /// The seam the tests drive: each `send` is one update.
    private final class ScriptedTyping: ChatListTypingObserving, @unchecked Sendable {
        let stream: AsyncStream<[String: ChatListTypers]>
        private let continuation: AsyncStream<[String: ChatListTypers]>.Continuation

        init() {
            (stream, continuation) = AsyncStream<[String: ChatListTypers]>.makeStream()
        }

        func typingUpdates() -> AsyncStream<[String: ChatListTypers]> {
            stream
        }

        func send(_ typers: [String: ChatListTypers]) {
            continuation.yield(typers)
        }
    }

    private var directory: URL?
    private var database: MsgrDatabase?
    private var model: ChatListModel?
    private let typing = ScriptedTyping()

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListModelTypingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let store = ConversationStore(database: database)
        let now = ChatListFixture.artboardNow(calendar: Self.calendar)
        try ChatListFixture.seedArtboard(into: store, now: now, calendar: Self.calendar, includeRequest: true)
        model = ChatListModel(
            makeStore: { store },
            now: { now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_US_POSIX"),
            sleep: { _ in },
            typing: typing
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ChatListModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }
        return model
    }

    private func row(_ model: ChatListModel, _ id: String) throws -> ChatRow {
        try XCTUnwrap(model.rows.first { $0.id == id })
    }

    private static func typers(_ names: String...) -> ChatListTypers {
        ChatListTypers(firstNames: names)
    }

    // MARK: - AC1 / AC9

    func testMarasRowTypesAloneWithItsTimeBadgeAndLabelIntact() async throws {
        let model = try await started()

        typing.send(["mara-okafor": Self.typers("Mara")])
        await waitUntil("Mara's row types") { model.rows.first?.typingText == "typing" }

        let mara = try row(model, "mara-okafor")
        XCTAssertEqual(mara.timeLabel, "14:06")
        XCTAssertEqual(mara.badgeText, "2")
        XCTAssertEqual(mara.preview, "Call me when you're free", "the stored preview must survive to come back")
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: mara, avatar: .initials),
            "Mara Okafor, 14:06, 2 unread, typing"
        )
        XCTAssertEqual(model.rows.filter { $0.typingText != nil }.map(\.id), ["mara-okafor"], "another row typed")
    }

    // MARK: - AC2

    func testAClearedEntryBringsThePreviewAndTheDraftBack() async throws {
        let model = try await started()
        typing.send(["mara-okafor": Self.typers("Mara"), "priya-lal": Self.typers("Priya")])
        await waitUntil("both rows type") { model.rows.filter { $0.typingText != nil }.count == 2 }

        typing.send([:])
        await waitUntil("both rows stop typing") { model.rows.allSatisfy { $0.typingText == nil } }

        XCTAssertEqual(try row(model, "mara-okafor").preview, "Call me when you're free")
        XCTAssertEqual(try row(model, "priya-lal").preview, "Draft: I can cover Thursday if")
        let mara = try row(model, "mara-okafor")
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: mara, avatar: .initials),
            "Mara Okafor, 14:06, 2 unread"
        )
    }

    // MARK: - AC3

    func testTheGroupRowReadsOneTwoThenThreeTypers() async throws {
        let model = try await started()
        let steps: [(ChatListTypers, String)] = [
            (Self.typers("Ines"), "Ines is typing"),
            (Self.typers("Ines", "Jonas"), "Ines and Jonas are typing"),
            (Self.typers("Ines", "Jonas", "Ama"), "3 people are typing"),
        ]
        for (typers, copy) in steps {
            typing.send(["tenants-union": typers])
            await waitUntil("the group row reads \(copy)") {
                model.rows.first { $0.id == "tenants-union" }?.typingText == copy
            }
        }
    }

    // MARK: - AC5

    func testMutedBlockedAndNoteToSelfNeverTypeWhileTheirEntriesAreNonEmpty() async throws {
        let database = try XCTUnwrap(database)
        try MessageStore(database: database).setMuted(true, conversationID: "dad")
        try ConversationStore(database: database).setBlocked(true, conversationID: "jonas-reyes")
        let model = try await started()

        typing.send([
            "dad": Self.typers("Dad"),
            "jonas-reyes": Self.typers("Jonas"),
            ConversationStore.noteToSelfID: Self.typers("Me"),
            ChatListFixture.requestID: Self.typers("Unknown"),
            "mara-okafor": Self.typers("Mara"),
        ])
        await waitUntil("the control row types") { model.rows.first?.typingText == "typing" }

        XCTAssertNil(try row(model, "dad").typingText, "a muted chat showed typing")
        XCTAssertNil(try row(model, "jonas-reyes").typingText, "a blocked chat showed typing")
        XCTAssertNil(try row(model, ConversationStore.noteToSelfID).typingText)
        XCTAssertFalse(model.rows.contains { $0.id == ChatListFixture.requestID }, "a request became a row")
    }

    // MARK: - AC10

    func testEveryTypingConversationShowsTypingWithNoCap() async throws {
        let model = try await started()
        let all = ["mara-okafor", "tenants-union", "dad", "family", "priya-lal"]

        typing.send(Dictionary(uniqueKeysWithValues: all.map { ($0, Self.typers("Ines")) }))
        await waitUntil("five rows type") { model.rows.filter { $0.typingText != nil }.count == all.count }

        XCTAssertEqual(Set(model.rows.filter { $0.typingText != nil }.map(\.id)), Set(all))
    }

    func testAStoreChangeKeepsTheTypingOnItsRow() async throws {
        let database = try XCTUnwrap(database)
        let model = try await started()
        typing.send(["dad": Self.typers("Dad")])
        await waitUntil("Dad types") { model.rows.first { $0.id == "dad" }?.typingText == "typing" }

        try ConversationStore(database: database).insertMessage(
            NewMessage(id: "mara-2", conversationID: "mara-okafor", timestamp: 1_791_385_000_000, body: "Later")
        )
        await waitUntil("Mara's new message lands") { model.rows.first?.preview == "Later" }

        XCTAssertEqual(try row(model, "dad").typingText, "typing")
    }

    func testStopDropsTheTyping() async throws {
        let model = try await started()
        typing.send(["mara-okafor": Self.typers("Mara")])
        await waitUntil("Mara types") { model.rows.first?.typingText == "typing" }

        model.stop()

        XCTAssertNil(model.rows.first?.typingText)
    }
}
