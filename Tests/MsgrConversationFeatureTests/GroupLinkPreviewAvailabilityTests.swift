import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// A real stored group must not offer metadata that its send transport cannot carry.
@MainActor
final class GroupLinkPreviewAvailabilityTests: XCTestCase {
    func testAStoredGroupOffersNoPreviewAndSchedulesNoFetch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        try GroupInfoFixture.seed(
            groups: GroupStore(database: database), conversations: ConversationStore(database: database),
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let messages = MessageStore(database: database)
        let messaging = RecordingMessaging()
        messaging.linkPreviews.configure(enabled: true, answer: nil)
        let model = ConversationModel(
            conversationID: GroupInfoFixture.conversationID, makeStore: { messages },
            messaging: messaging, groups: FixtureGroupManaging()
        )
        defer { model.stop() }
        model.start()
        await waitUntil("the stored group and enabled preview preference load") {
            model.phase == .ready && model.linkPreviewsEnabled
        }
        XCTAssertTrue(model.isGroup)
        model.draft = "Read https://news.example/story"
        let offered = model.linkPreviewOfferURL
        model.generateLinkPreview()
        XCTAssertNil(offered, "an unsupported group preview was offered")
        XCTAssertEqual(model.linkPreview, .idle, "group Generate scheduled preview work")
        XCTAssertNil(model.linkPreviewFetch, "group Generate created a fetch task")
        XCTAssertEqual(messaging.linkPreviews.fetches, 0)
    }
}
