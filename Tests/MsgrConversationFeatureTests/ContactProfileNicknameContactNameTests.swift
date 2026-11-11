import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-18.5-IOS review: a contact known only by its stored address-book name (no profile name, no username). While a
/// nickname is set the conversation title IS the nickname, so the sheet must name — and the empty-draft preview must
/// show — what the nickname replaces (the contact name, as the chat list would after a removal), never the title.
/// Over a real encrypted temp database; every wait is on the model's observed change, bounded.
@MainActor
final class ContactProfileNicknameContactNameTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var database: MsgrDatabase?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactProfileNicknameContactNameTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
        try PeerProfileStore(database: database).rememberContactName(
            aci: ConversationFixture.peerAci,
            name: "Mara Okafor"
        )
    }

    override func tearDown() async throws {
        conversation?.stop()
        conversation = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheSheetAndPreviewNameTheContactNameNotTheNickname() async throws {
        let messages = try XCTUnwrap(messages)
        try PeerProfileStore(database: XCTUnwrap(database)).setNickname(
            conversationID: ConversationFixture.conversationID,
            nickname: ContactNickname("Mars"),
            now: 1000
        )
        let clock = clock
        let conversation = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        self.conversation = conversation
        conversation.start()
        await waitUntil("the conversation loads") { conversation.phase == .ready }
        let profile = conversation.makeContactProfileModel()
        await waitUntil("the nickname arrives") { profile.nickname == "Mars" }
        XCTAssertEqual(profile.name, "Mars", "the title is not the nickname")
        XCTAssertNil(profile.profileName)
        XCTAssertNil(profile.details.username)

        XCTAssertEqual(profile.nicknameSheetTitle, "Nickname for Mara Okafor")
        XCTAssertEqual(
            profile.nicknameSheetCopy,
            "Only you see this. It replaces their profile name and username everywhere in the app, "
                + "on all your linked devices. Mara is never told."
        )

        profile.beginEditingNickname()
        XCTAssertEqual(profile.nicknamePreviewName, "Mars")
        profile.updateNicknameDraft("")
        XCTAssertEqual(profile.nicknamePreviewName, "Mara Okafor", "the empty-draft preview shows the nickname")
        XCTAssertEqual(profile.nicknamePreviewInitials, AvatarMonogram.initials(for: "Mara Okafor"))
    }
}
