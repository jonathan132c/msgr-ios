import Foundation
@testable import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.6-IOS: `ChatListModel.newMessageContacts()` over a real encrypted database seeded with the split view
/// artboard (`seedSplitView`: Mara Okafor, Dad, Jonas Reyes and Priya Lal as direct chats; Tenants Union and Family
/// groups; Note to Self; two requests, one blocked). The list is the accepted, unblocked direct chats by name, however
/// the chat list is filtered or searched.
@MainActor
final class ChatListModelNewMessageTests: XCTestCase {
    private var directory: URL?
    private var model: ChatListModel?

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let now = ChatListFixture.artboardNow(calendar: calendar)

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListModelNewMessageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedSplitView(into: store, now: Self.now, calendar: Self.calendar)
        let now = Self.now
        model = ChatListModel(
            makeStore: { store }, now: { now }, calendar: Self.calendar, locale: Locale(identifier: "en_US_POSIX"),
            sleep: { _ in }
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheArtboardFixtureYieldsItsFourDirectContactsByName() async throws {
        let model = try XCTUnwrap(model)
        let contacts = await model.newMessageContacts()
        XCTAssertEqual(contacts.map(\.name), ["Dad", "Jonas Reyes", "Mara Okafor", "Priya Lal"])
        XCTAssertEqual(contacts.map(\.id), ["dad", "jonas-reyes", "mara-okafor", "priya-lal"])
        XCTAssertFalse(model.newMessageContactsFailed)
    }

    func testTheListIgnoresTheSelectedFolderAndTheSearchText() async throws {
        let model = try XCTUnwrap(model)
        model.start()
        model.select(.unread)
        model.searchText = "zzz"
        let contacts = await model.newMessageContacts()
        XCTAssertEqual(contacts.count, 4)
    }

    func testAFailedReadAnswersNoneAndSaysSo() async {
        let now = Self.now
        let unopenable: @Sendable () throws(MsgrStorageError) -> ConversationStore = { throw .couldNotOpenDatabase }
        let failing = ChatListModel(
            makeStore: unopenable, now: { now }, calendar: Self.calendar,
            locale: Locale(identifier: "en_US_POSIX"), sleep: { _ in }
        )
        let contacts = await failing.newMessageContacts()
        XCTAssertTrue(contacts.isEmpty)
        XCTAssertTrue(failing.newMessageContactsFailed)
    }
}
