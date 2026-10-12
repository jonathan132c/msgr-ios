import Foundation
import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.5-IOS: `ChatListModel` over a real encrypted database on a temp path, seeded with the Main artboard's
/// conversations (`ChatListFixture`). Every wait is on the model's own observed change, bounded at 1 s.
@MainActor
final class ChatListModelTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var model: ChatListModel?

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let now = ChatListFixture.artboardNow(calendar: calendar)

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedArtboard(into: store, now: Self.now, calendar: Self.calendar, includeRequest: true)
        self.store = store
        model = Self.makeModel { store }
        RecordingURLProtocol.reset()
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The search debounce is waited out by `sleep`, immediate unless a test passes a `SleepGate`.
    private static func makeModel(
        searchDebounce: Duration = .milliseconds(250),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in },
        _ makeStore: @escaping @Sendable () throws(MsgrStorageError) -> ConversationStore
    ) -> ChatListModel {
        let now = now
        return ChatListModel(
            makeStore: makeStore,
            now: { now },
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX"),
            searchDebounce: searchDebounce,
            sleep: sleep
        )
    }

    private func started() async throws -> ChatListModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }
        return model
    }

    // MARK: - AC1

    func testTheSevenArtboardRowsRenderInOrderWithOnlyMarasBadge() async throws {
        let model = try await started()

        XCTAssertEqual(model.rows.map(\.id), ChatListFixture.artboardOrder)
        XCTAssertEqual(
            model.rows.map(\.name),
            ["Mara Okafor", "Note to Self", "Tenants Union", "Dad", "Family", "Jonas Reyes", "Priya Lal"]
        )
        XCTAssertEqual(
            model.rows.map(\.timeLabel),
            ["14:06", "Pinned", "13:40", "11:15", "Yesterday", "Yesterday", "Mon"]
        )
        XCTAssertEqual(
            model.rows.map(\.preview),
            [
                "Call me when you're free",
                "Boarding pass.pdf",
                "Ines: @you can you bring the sign-in sheet?",
                "Voice message · 0:42",
                "Sofia sent 6 photos",
                "Missed voice call",
                "Draft: I can cover Thursday if",
            ]
        )
        XCTAssertEqual(model.rows.map(\.badgeText), ["2", nil, nil, nil, nil, nil, nil])
        XCTAssertEqual(model.rows.first?.accessibilityLabel, "Mara Okafor, 14:06, 2 unread")
        XCTAssertEqual(model.rows.map(\.initials), ["MO", "NT", "TU", "DA", "FA", "JR", "PL"])
        XCTAssertEqual(model.folders.map(\.name), ["Work", "Family"])
    }

    // MARK: - AC2

    func testUnreadLeavesOnlyMaraAndAllBringsAllSevenBack() async throws {
        let model = try await started()

        model.select(.unread)
        await waitUntil("only Mara is listed") { model.rows.map(\.id) == ["mara-okafor"] }
        XCTAssertFalse(model.showsRequestRow, "the request row belongs to the unfiltered list")

        model.select(.all)
        await waitUntil("all seven are back") { model.rows.count == 7 }
        XCTAssertEqual(model.rows.map(\.id), ChatListFixture.artboardOrder)
        XCTAssertTrue(model.showsRequestRow)
    }

    func testAFolderChipListsOnlyThatFoldersConversations() async throws {
        let model = try await started()
        let family = try XCTUnwrap(model.folders.first { $0.name == "Family" })

        model.select(.folder(family.id))

        await waitUntil("only the Family group is listed") { model.rows.map(\.id) == ["family"] }
    }

    // MARK: - AC3

    func testSearchTenantListsOnlyTenantsUnionWithoutAnyNetworkRequest() async throws {
        XCTAssertTrue(URLProtocol.registerClass(RecordingURLProtocol.self))
        defer { URLProtocol.unregisterClass(RecordingURLProtocol.self) }
        let model = try await started()

        model.searchText = "tenant"

        await waitUntil("the search narrows to Tenants Union") { model.rows.map(\.id) == ["tenants-union"] }
        XCTAssertFalse(model.showsRequestRow, "the request row hides while searching")
        XCTAssertEqual(RecordingURLProtocol.requests.count, 0, "the search reached for the network")

        model.searchText = ""
        await waitUntil("clearing the search restores the list") { model.rows.count == 7 }
    }

    // MARK: - AC4

    func testBackgroundInsertUpdatesTheRowWithinOneSecond() async throws {
        let model = try await started()
        let store = try XCTUnwrap(store)
        let timestamp = Int64((Self.now.timeIntervalSince1970 - 60) * 1000)
        let message = NewMessage(id: "dad-2", conversationID: "dad", timestamp: timestamp, body: "Landed safely")

        DispatchQueue.global(qos: .userInitiated).async {
            try? store.insertMessage(message)
        }

        await waitUntil("Dad's row shows the new message", timeout: 1) {
            model.rows.first { $0.id == "dad" }?.preview == "Landed safely"
        }
        XCTAssertEqual(
            model.rows.map(\.id),
            ["mara-okafor", "note-to-self", "dad", "tenants-union", "family", "jonas-reyes", "priya-lal"],
            "Dad moved above the older unpinned rows"
        )
        XCTAssertEqual(model.rows.first { $0.id == "dad" }?.timeLabel, "14:59")
        let entry = try store.snapshot(ChatListQuery()).entries.first { $0.id == "dad" }
        XCTAssertEqual(entry?.lastMessageAt, timestamp)
    }

    // MARK: - AC5

    func testAPendingRequestIsCountedAndShownOnlyOnTheUnfilteredList() async throws {
        let model = try await started()

        XCTAssertEqual(model.requestCount, 1)
        XCTAssertTrue(model.showsRequestRow)
        XCTAssertFalse(model.rows.contains { $0.id == ChatListFixture.requestID }, "a request is never a row")
    }

    // MARK: - Actions

    func testCreatingAFolderAndAssigningAChatUpdatesTheList() async throws {
        let model = try await started()

        let trips = try model.createFolder(name: "Trips")
        await waitUntil("the new chip appears") { model.folders.map(\.name) == ["Work", "Family", "Trips"] }
        XCTAssertThrowsError(try model.createFolder(name: "trips")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }

        try model.assign("dad", to: trips.id)
        model.select(.folder(trips.id))
        await waitUntil("Dad is filed under Trips") { model.rows.map(\.id) == ["dad"] }

        try model.assign("dad", to: nil)
        await waitUntil("Trips is empty again") { model.rows.isEmpty }
    }

    func testOpeningADirectConversationByAciAddsAnUnknownRowWithoutTheAci() async throws {
        let model = try await started()
        let aci = "8c4a2e6b-1f3d-4a5b-9c7d-0e1f2a3b4c5d"

        let id = try model.openDirectConversation(aci: aci)

        await waitUntil("the new conversation is listed") { model.rows.contains { $0.id == id } }
        let row = try XCTUnwrap(model.rows.first { $0.id == id })
        XCTAssertEqual(row.name, "Unknown")
        XCTAssertFalse(row.accessibilityLabel.contains(aci))
        XCTAssertEqual(try model.openDirectConversation(aci: aci.uppercased()), id)
        XCTAssertThrowsError(try model.openDirectConversation(aci: "+15550101234")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidAci)
        }
    }

    func testAStoreThatCannotOpenIsFailed() async {
        let model = Self.makeModel { () throws(MsgrStorageError) in throw .keychainUnavailable }
        self.model = model

        model.start()

        await waitUntil("the failed open is reported") { model.phase == .failed }
        XCTAssertEqual(model.rows, [])
    }
}

/// MSGR-11.13-IOS: the store opens off the main actor, and search (never a chip) is debounced.
extension ChatListModelTests {
    // MARK: - The open leaves the main actor

    func testTheStoreOpensOffTheMainActor() async throws {
        let store = try XCTUnwrap(store)
        let openedOnMain = LockedValue<Bool?>(nil)
        let model = Self.makeModel { () throws(MsgrStorageError) in
            openedOnMain.update { $0 = Thread.isMainThread }
            return store
        }
        self.model = model

        model.start()

        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }
        XCTAssertEqual(openedOnMain.current, false, "the encrypted database was opened on the main thread")
    }

    func testAFailedOpenIsRetriedByTheNextStart() async throws {
        let store = try XCTUnwrap(store)
        let attempts = LockedValue(0)
        let model = Self.makeModel { () throws(MsgrStorageError) in
            let attempt = attempts.update { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw .keychainUnavailable
            }
            return store
        }
        self.model = model

        model.start()
        await waitUntil("the first open fails") { model.phase == .failed }
        model.start()

        await waitUntil("the retry loads the list") { model.phase == .ready && model.rows.count == 7 }
        XCTAssertEqual(attempts.current, 2)
    }

    func testStopDuringAnOpenNeverStartsObserving() async throws {
        let store = try XCTUnwrap(store)
        let entered = expectation(description: "the open is in flight")
        let returned = expectation(description: "the cancelled open returned")
        let release = DispatchSemaphore(value: 0)
        let model = Self.makeModel { () throws(MsgrStorageError) in
            entered.fulfill()
            release.wait()
            defer { returned.fulfill() }
            return store
        }
        self.model = model

        model.start()
        await fulfillment(of: [entered], timeout: 1)
        model.stop()
        release.signal()
        await fulfillment(of: [returned], timeout: 1)

        XCTAssertEqual(model.phase, .loading, "a cancelled open reached the model")
        XCTAssertEqual(model.rows, [])
    }

    // MARK: - Search is debounced, chips are not

    func testRapidSearchKeystrokesRestartTheObservationOnceTypingPauses() async throws {
        let store = try XCTUnwrap(store)
        let gate = SleepGate()
        let debounce = Duration.milliseconds(320)
        let model = Self.makeModel(searchDebounce: debounce, sleep: gate.sleeper) { store }
        self.model = model
        model.start()
        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }

        model.searchText = "t"
        model.searchText = "te"
        model.searchText = "tenant"

        await waitUntil("each keystroke cancelled the one before") {
            gate.requested.count == 3 && gate.cancelled == 2
        }
        XCTAssertEqual(gate.requested, [debounce, debounce, debounce])
        XCTAssertEqual(model.rows.count, 7, "the observation restarted before typing paused")

        gate.release()

        await waitUntil("the last query wins") { model.rows.map(\.id) == ["tenants-union"] }
    }

    func testAFilterChipAppliesWithoutWaitingOnTheSearchDebounce() async throws {
        let store = try XCTUnwrap(store)
        let gate = SleepGate()
        let model = Self.makeModel(sleep: gate.sleeper) { store }
        self.model = model
        model.start()
        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }

        model.searchText = "tenant"
        await waitUntil("the search restart is pending") { gate.requested.count == 1 }
        model.select(.unread)

        // Tenants Union is read, so Unread with the pending "tenant" folded in lists nothing; the gate never opened.
        await waitUntil("Unread applies with the typed text") { model.phase == .ready && model.rows.isEmpty }
        await waitUntil("the chip cancelled the pending restart") { gate.cancelled == 1 }
    }
}
