import Foundation
@testable import MsgrAppShell
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.3-IOS: the PRODUCTION launch open (`AppEnvironment.openSharedStore`, the body of `LaunchDatabase`) deletes
/// every story that expired while the app was closed, on the stories clock, before any consumer reads — and keeps a
/// story still inside its 24 h.
final class StoryLaunchPurgeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoryLaunchPurgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheLaunchOpenPurgesExpiredStoriesOnly() throws {
        let container = try XCTUnwrap(directory).appendingPathComponent("container", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let keychain = InMemoryKeychain()
        let attachments = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: container))
        let now = StoryExpiryFixture.now
        let earlier = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: container), keychain: keychain)
        _ = try ConversationStore(database: earlier).openOrCreateDirectConversation(aci: StoryExpiryFixture.author)
        let seeding = StoryStore(database: earlier, now: { now })
        for (age, guid) in [(Int64(86_399_000), "expires-while-closed"), (Int64(3_600_000), "still-live")] {
            let refused = try seeding.receive(
                NewStory(timestamp: now - age, body: guid, background: "#3E6B14", font: "body"),
                authorAci: StoryExpiryFixture.author,
                guid: guid,
                receivedAt: now
            )
            XCTAssertNil(refused)
        }
        try earlier.close()

        let launchedAt = now + 1000
        let database = try AppEnvironment.openSharedStore(
            root: container,
            legacyRoot: nil,
            keychain: keychain,
            attachmentStore: attachments,
            storyNow: { launchedAt }
        )
        defer { try? database.close() }

        let records = try StoryStore(database: database, now: { launchedAt }).records()
        XCTAssertEqual(records.map(\.content.body), ["still-live"], "the launch open must delete only expired stories")
    }
}
