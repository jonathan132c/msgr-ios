import Foundation
@testable import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import Observation
import XCTest

/// MSGR-33.7-IOS: the open iPad New message sheet's contacts follow the peer's STORED "allows screenshots" flag over a
/// real encrypted database: a fetch that changes it redraws the row's dot with the sheet still open.
@MainActor
final class NewMessageScreenshotDotTests: XCTestCase {
    private static let peer = "00000000-0000-4000-8000-000000000011"
    private static let key = Data(repeating: 7, count: PeerProfileStore.keyLength)

    /// What the sheet shows, as its `@State` would hold it.
    @MainActor
    @Observable
    final class Sheet {
        var contacts: [NewMessageContact] = []
    }

    private var directory: URL?

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheOpenSheetFollowsThePeersStoredFlag() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NewMessageScreenshotDotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        let conversationID = try store.openOrCreateDirectConversation(aci: Self.peer)
        let peers = PeerProfileStore(database: database)
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        let model = ChatListModel(
            makeStore: { store }, now: { Date() }, calendar: .current, locale: Locale(identifier: "en_US_POSIX"),
            sleep: { _ in }
        )
        let sheet = Sheet()
        let observing = Task { await model.observeNewMessageContacts { sheet.contacts = $0 } }
        defer { observing.cancel() }
        await waitUntil("the contact is listed", timeout: 5) { sheet.contacts.map(\.id) == [conversationID] }
        XCTAssertEqual(sheet.contacts.map(\.screenshotsAllowed), [false])

        try setFlag(true, peers)
        await waitUntil("the dot appears", timeout: 5) { sheet.contacts.first?.screenshotsAllowed == true }
        try setFlag(false, peers)
        await waitUntil("the dot goes", timeout: 5) { sheet.contacts.first?.screenshotsAllowed == false }
        XCTAssertFalse(model.newMessageContactsFailed)
    }

    func testAStoreThatCannotOpenAnswersNoneAndSaysSo() async {
        let failing = ChatListModel(
            makeStore: { () throws(MsgrStorageError) -> ConversationStore in throw .couldNotOpenDatabase },
            now: { Date() }, calendar: .current, locale: Locale(identifier: "en_US_POSIX"), sleep: { _ in }
        )
        var shown: [NewMessageContact]?
        await failing.observeNewMessageContacts { shown = $0 }
        XCTAssertEqual(shown?.isEmpty, true)
        XCTAssertTrue(failing.newMessageContactsFailed)
    }

    /// A completed profile fetch storing `allowed`, as `ProfileRefresher` records one.
    private func setFlag(_ allowed: Bool, _ peers: PeerProfileStore) throws {
        let profile = FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: allowed)
        XCTAssertTrue(try peers.recordFetch(aci: Self.peer, key: Self.key, profile: profile, now: 1))
    }
}
