import Foundation
import MsgrCore
@testable import MsgrStorage
import XCTest

final class StoryPrivacyRaceTests: XCTestCase {
    func testReceiveAlreadyInTransactionCannotLeaveRowsAfterDisableCompletes() async throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let party = try Fixture.party(name: "receiver", in: root)
        let author = UUID().uuidString.lowercased()
        _ = try ConversationStore(database: party.database).openOrCreateDirectConversation(aci: author)
        let store = StoryStore(database: party.database)
        let entered = expectation(description: "receive owns the transaction before disabling")
        let release = DispatchSemaphore(value: 0)
        let receiving = Task.detached {
            try party.store.withTransaction { context in
                entered.fulfill()
                guard release.wait(timeout: .now() + 5) == .success else { throw MsgrStorageError.writeFailed }
                return try store.receive(
                    NewStory(timestamp: 100, body: "in flight", background: "#3E6B14", font: "body"),
                    authorAci: author, guid: "racing", receivedAt: 100, context: context
                )
            }
        }
        await fulfillment(of: [entered], timeout: 3)
        let disableStarted = expectation(description: "disable submitted while receive owns the queue")
        let disabling = Task.detached {
            var off = PrivacyPreferences.defaults
            off.stories = false
            disableStarted.fulfill()
            try PreferencesStore(database: party.database).write(off)
        }
        await fulfillment(of: [disableStarted], timeout: 3)
        release.signal()
        let reason = try await receiving.value
        try await disabling.value
        XCTAssertNil(reason)
        XCTAssertFalse(try PreferencesStore(database: party.database).read().stories)
        XCTAssertTrue(try store.records().isEmpty)
        XCTAssertTrue(try MessageStore(database: party.database).isProcessed(guid: "racing"))
    }

    func testReceiveUsingAStoreCreatedBeforeDisableReadsPersistedGateInsideItsTransaction() throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let party = try Fixture.party(name: "receiver", in: root)
        let author = UUID().uuidString.lowercased()
        _ = try ConversationStore(database: party.database).openOrCreateDirectConversation(aci: author)
        let staleStore = StoryStore(database: party.database)
        var off = PrivacyPreferences.defaults
        off.stories = false
        try PreferencesStore(database: party.database).write(off)
        let reason = try party.store.withTransaction { context in
            try staleStore.receive(
                NewStory(timestamp: 100, body: "late", background: "#3E6B14", font: "body"),
                authorAci: author,
                guid: "late",
                receivedAt: 100,
                context: context
            )
        }
        XCTAssertEqual(reason, .disabled)
        XCTAssertTrue(try staleStore.records().isEmpty)
        XCTAssertTrue(try MessageStore(database: party.database).isProcessed(guid: "late"))
    }
}
