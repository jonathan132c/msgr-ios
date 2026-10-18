import Foundation
import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.7-IOS: the Message requests list over a real encrypted database seeded with the Main artboard and its one
/// request. Every wait is on the model's own observed change, bounded at 1 s.
@MainActor
final class MessageRequestsModelTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var chatList: ChatListModel?
    private var requests: MessageRequestsModel?

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessageRequestsModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        let now = ChatListFixture.artboardNow(calendar: Self.calendar)
        try ChatListFixture.seedArtboard(into: store, now: now, calendar: Self.calendar, includeRequest: true)
        self.store = store
        chatList = ChatListModel(
            makeStore: { store },
            now: { now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    override func tearDown() async throws {
        requests?.stop()
        chatList?.stop()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheRequestsListShowsOnlyThePendingRequestAndFollowsAccept() async throws {
        let chatList = try XCTUnwrap(chatList)
        let requests = chatList.makeRequestsModel()
        self.requests = requests
        chatList.start()
        requests.start()
        await waitUntil("both load") {
            chatList.phase == .ready && requests.phase == .ready && !requests.rows.isEmpty
        }

        XCTAssertEqual(requests.rows.map(\.id), [ChatListFixture.requestID])
        XCTAssertEqual(requests.rows.first?.name, "Unknown", "never a number or an aci")
        XCTAssertEqual(chatList.requestCount, 1)
        XCTAssertFalse(chatList.rows.contains { $0.id == ChatListFixture.requestID })

        try XCTUnwrap(store).acceptRequest(conversationID: ChatListFixture.requestID)

        await waitUntil("accept moves it into the list") {
            requests.rows.isEmpty && chatList.requestCount == 0
                && chatList.rows.contains { $0.id == ChatListFixture.requestID }
        }
    }

    func testABlockedRequestLeavesBothListsAndTheCount() async throws {
        let chatList = try XCTUnwrap(chatList)
        let requests = chatList.makeRequestsModel()
        self.requests = requests
        chatList.start()
        requests.start()
        await waitUntil("both load") { chatList.requestCount == 1 && requests.rows.count == 1 }

        try XCTUnwrap(store).setBlocked(true, conversationID: ChatListFixture.requestID)

        await waitUntil("the block hides it") { chatList.requestCount == 0 && requests.rows.isEmpty }
        XCTAssertFalse(chatList.showsRequestRow)
        XCTAssertFalse(chatList.rows.contains { $0.id == ChatListFixture.requestID })
        XCTAssertEqual(requests.notice, .empty, "loaded with no request: the empty line")
    }

    /// MSGR-11.32-IOS: a store that cannot be opened is a visible failure line, never a blank screen.
    func testAStoreThatCannotOpenShowsTheFailureNotice() async {
        let requests = MessageRequestsModel { () throws(MsgrStorageError) in throw .keychainUnavailable }
        self.requests = requests
        XCTAssertNil(requests.notice, "nothing while loading")

        requests.start()

        await waitUntil("the failed open is reported") { requests.phase == .failed }
        XCTAssertEqual(requests.notice, .failed)
        XCTAssertEqual(requests.rows, [])
    }

    func testALoadedListWithRowsShowsNoNotice() async throws {
        let requests = try XCTUnwrap(chatList).makeRequestsModel()
        self.requests = requests

        requests.start()

        await waitUntil("the request loads") { requests.rows.count == 1 }
        XCTAssertNil(requests.notice)
    }
}
