import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-18.5-IOS: the contact profile's nickname over a real encrypted temp database seeded with the Conversation
/// artboard and the recording messaging fake. The row, title and subtitle follow the STORE (written through the same
/// `PeerProfileStore` call the live seam makes, observed by the conversation's one snapshot); the sheet's draft is
/// capped
/// at 32 user-perceived characters, Save is enabled only for a changed, non-blank draft, and every write goes through
/// `ConversationMessaging.setNickname`. Every wait is on the model's observed change or the fake's call, bounded.
@MainActor
final class ContactProfileNicknameModelTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let profileKey = Data(repeating: 0x21, count: PeerProfileStore.keyLength)

    private var directory: URL?
    private var database: MsgrDatabase?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContactProfileNicknameModelTests-\(UUID().uuidString)", isDirectory: true)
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
        let peers = PeerProfileStore(database: database)
        try peers.learnProfileKey(aci: ConversationFixture.peerAci, key: Self.profileKey)
        try peers.recordFetch(
            aci: ConversationFixture.peerAci,
            key: Self.profileKey,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        )
        try peers.rememberUsername(aci: ConversationFixture.peerAci, username: XCTUnwrap(Username("mara.42")))
    }

    override func tearDown() async throws {
        conversation?.stop()
        conversation = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openProfile() async throws -> ContactProfileModel {
        let messages = try XCTUnwrap(messages)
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
        await waitUntil("the profile name arrives") { profile.profileName != nil }
        return profile
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    /// What the live seam does: store (or remove) the nickname.
    private func store(_ nickname: String?, now: Int64) throws {
        try PeerProfileStore(database: XCTUnwrap(database)).setNickname(
            conversationID: ConversationFixture.conversationID,
            nickname: nickname.flatMap(ContactNickname.init),
            now: now
        )
    }

    func testWithoutANicknameTheRowOffersOneAndNoSubtitleShows() async throws {
        let profile = try await openProfile()

        XCTAssertEqual(profile.nicknameRowTitle, "Add nickname")
        XCTAssertNil(profile.nickname)
        XCTAssertNil(profile.nicknameSubtitle)
        XCTAssertFalse(profile.canRemoveNickname)
        XCTAssertEqual(profile.nicknameSheetTitle, "Nickname for Mara Okafor")
        XCTAssertEqual(
            profile.nicknameSheetCopy,
            "Only you see this. It replaces their profile name and username everywhere in the app, "
                + "on all your linked devices. Mara is never told."
        )
    }

    func testSaveGoesThroughTheSeamAndTheProfileFollowsTheStore() async throws {
        let profile = try await openProfile()
        profile.beginEditingNickname()
        XCTAssertTrue(profile.isEditingNickname)
        XCTAssertEqual(profile.nicknameDraft, "")
        profile.updateNicknameDraft("  Mars ")
        XCTAssertTrue(profile.canSaveNickname)
        XCTAssertEqual(profile.nicknamePreviewName, "Mars")
        XCTAssertEqual(profile.nicknamePreviewInitials, "MA")

        await profile.saveNickname()?.value

        XCTAssertEqual(
            messaging.calls.last,
            .setNickname(conversationID: ConversationFixture.conversationID, nickname: "Mars")
        )
        XCTAssertFalse(profile.isEditingNickname, "the sheet stayed up after a stored save")
        XCTAssertEqual(profile.nicknameRowTitle, "Add nickname", "the row changed before the store did")

        try store("Mars", now: 1000)
        await waitUntil("the profile reads the nickname") { profile.name == "Mars" }
        XCTAssertEqual(profile.nicknameRowTitle, "Nickname: Mars")
        XCTAssertEqual(profile.nicknameSubtitle, "Nickname · profile name Mara Okafor")
        XCTAssertEqual(try XCTUnwrap(conversation).header.initials, "MA", "the initials do not follow the name")
        XCTAssertTrue(profile.canRemoveNickname)
        XCTAssertEqual(profile.nicknameSheetTitle, "Nickname for Mara Okafor")

        // Reopening pre-fills the stored nickname; an unchanged draft cannot be saved.
        profile.beginEditingNickname()
        XCTAssertEqual(profile.nicknameDraft, "Mars")
        XCTAssertFalse(profile.canSaveNickname, "an unchanged nickname can be saved")
    }

    func testRemoveGoesThroughTheSeamAndTheTitleFallsBack() async throws {
        let profile = try await openProfile()
        try store("Mars", now: 1000)
        await waitUntil("the nickname arrives") { profile.nickname == "Mars" }

        profile.beginEditingNickname()
        await profile.removeNickname()?.value
        XCTAssertEqual(
            messaging.calls.last,
            .setNickname(conversationID: ConversationFixture.conversationID, nickname: nil)
        )

        try store(nil, now: 2000)
        await waitUntil("the title falls back") { profile.name == "Mara Okafor" }
        XCTAssertNil(profile.nicknameSubtitle)
        XCTAssertEqual(profile.nicknameRowTitle, "Add nickname")
        XCTAssertFalse(profile.canRemoveNickname)
    }

    func testTheDraftRefusesInputPastThirtyTwoCharactersAndCountsGraphemes() async throws {
        let profile = try await openProfile()
        profile.beginEditingNickname()

        profile.updateNicknameDraft(String(repeating: "a", count: 33))
        XCTAssertEqual(profile.nicknameDraft, String(repeating: "a", count: 32))
        XCTAssertEqual(profile.nicknameCounter, "32/32")

        // 33 flags are 132 UTF-16 units: a UTF-16 cap would keep 16 flags, the grapheme cap keeps 32.
        profile.updateNicknameDraft(String(repeating: "🇳🇬", count: 33))
        XCTAssertEqual(profile.nicknameDraft.count, 32)
        XCTAssertEqual(profile.nicknameCounter, "32/32")
        XCTAssertTrue(profile.canSaveNickname)
    }

    func testSaveIsDisabledForASpacesOnlyField() async throws {
        let profile = try await openProfile()
        profile.beginEditingNickname()
        profile.updateNicknameDraft("     ")

        XCTAssertFalse(profile.canSaveNickname)
        XCTAssertNil(profile.saveNickname(), "a blank nickname was saved")
        XCTAssertFalse(messaging.calls.contains {
            if case .setNickname = $0 {
                true
            } else {
                false
            }
        })
    }

    func testCancelWritesNothingAndAFailedSaveSaysSo() async throws {
        let profile = try await openProfile()
        profile.beginEditingNickname()
        profile.updateNicknameDraft("Mars")
        profile.cancelNickname()
        XCTAssertFalse(profile.isEditingNickname)
        XCTAssertFalse(messaging.calls.contains {
            if case .setNickname = $0 {
                true
            } else {
                false
            }
        })

        messaging.failNextSetNickname()
        profile.beginEditingNickname()
        profile.updateNicknameDraft("Mars")
        await profile.saveNickname()?.value
        XCTAssertTrue(profile.nicknameFailed)
        XCTAssertTrue(profile.isEditingNickname, "a failed save closed the sheet")
    }

    func testTheSafetyNumberCopyUsesTheDisplayedName() async throws {
        let profile = try await openProfile()
        let plain = profile.makeSafetyNumberModel()
        XCTAssertEqual(
            plain.explanation,
            "Compare this with Mara Okafor's screen, or scan their code, to confirm nobody is between you."
        )
        XCTAssertNil(plain.nicknameNote)
        XCTAssertEqual(plain.verifiedFootnote, "A check shows next to Mara Okafor in your chats.")

        try store("Mars", now: 1000)
        await waitUntil("the nickname arrives") { profile.name == "Mars" }
        let nicknamed = profile.makeSafetyNumberModel()
        XCTAssertEqual(
            nicknamed.explanation,
            "Compare this with Mars's screen, or scan their code, to confirm nobody is between you."
        )
        XCTAssertEqual(nicknamed.nicknameNote, "Mars is your nickname for Mara Okafor.")
        XCTAssertEqual(nicknamed.verifiedFootnote, "A check shows next to Mars in your chats.")
    }
}
