import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: the group conversation on the seeded artboard group (`GroupInfoFixture`) in a real encrypted temp
/// database — sender names on incoming bubbles (never an aci), the group system rows, the header opening Group info,
/// and
/// @mention autocomplete over the roster.
@MainActor
final class GroupConversationTests: XCTestCase {
    private var directory: URL?
    private var model: ConversationModel?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GroupConversationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        try GroupInfoFixture.seed(
            groups: GroupStore(database: database),
            conversations: ConversationStore(database: database),
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let messages = MessageStore(database: database)
        model = ConversationModel(
            conversationID: GroupInfoFixture.conversationID,
            makeStore: { messages },
            messaging: RecordingMessaging(),
            groups: FixtureGroupManaging()
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testIncomingGroupBubblesCarryTheSendersNameAndSystemRowsTheirText() async throws {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the group loaded") { model.phase == .ready }

        XCTAssertTrue(model.isGroup)
        XCTAssertEqual(model.header.name, "Tenants Union")
        XCTAssertEqual(model.header.subtitle, "Disappears after 4 weeks")
        XCTAssertEqual(model.rows.map(\.text), [
            "Ines added Priya", "Meeting moved to Thursday at 7", "You changed the group name",
        ])
        XCTAssertEqual(model.rows.map(\.kind), [.system, .incoming, .system])
        XCTAssertEqual(model.rows.map(\.senderName), [nil, "Ines Vidal", nil])
        XCTAssertTrue(model.rows[1].accessibilityLabel.hasPrefix("Ines Vidal: Meeting moved"))
        XCTAssertFalse(
            model.rows.contains { $0.accessibilityLabel.contains(GroupInfoFixture.inesAci) },
            "an aci reached the screen"
        )
        let info = model.makeGroupInfoModel()
        XCTAssertEqual(info.tintIndex, model.header.tintIndex)
        await info.load()
        XCTAssertEqual(info.name, "Tenants Union")
    }

    func testMentionAutocompleteOffersTheRosterAndCompletesTheDraft() async throws {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the roster loaded") { model.rosterNames == ["Ines Vidal"] }

        model.draft = "see you @"
        XCTAssertEqual(model.mentionCandidates, ["Ines Vidal"])
        model.draft = "see you @x"
        XCTAssertEqual(model.mentionCandidates, [])
        model.draft = "see you @in"
        model.insertMention("Ines Vidal")
        XCTAssertEqual(model.draft, "see you @Ines Vidal ")
        XCTAssertEqual(model.mentionCandidates, [])
    }
}
