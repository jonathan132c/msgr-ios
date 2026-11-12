import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-11.141-IOS (review nit of MSGR-18.5-IOS): a nickname write in flight marks the sheet busy. While the recording
/// fake holds `setNickname` open, Save is disabled and a second Save / Return / Remove is refused, so the seam sees
/// exactly one write; the busy state clears when the write returns AND when it throws. Over a real encrypted temp
/// database seeded with the Conversation artboard; every wait is on the fake's recorded call, its released
/// continuation or the model's observed change — never a sleep.
@MainActor
final class ContactProfileNicknameInFlightTests: XCTestCase {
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
            .appendingPathComponent("ContactProfileNicknameInFlightTests-\(UUID().uuidString)", isDirectory: true)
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
        messaging.releaseSetNickname()
        conversation?.stop()
        conversation = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openProfile(nickname: String? = nil) async throws -> ContactProfileModel {
        let messages = try XCTUnwrap(messages)
        if let nickname {
            try PeerProfileStore(database: XCTUnwrap(database)).setNickname(
                conversationID: ConversationFixture.conversationID,
                nickname: ContactNickname(nickname),
                now: 1000
            )
        }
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
        if let nickname {
            await waitUntil("the nickname arrives") { profile.nickname == nickname }
        }
        return profile
    }

    private var nicknameWrites: Int {
        messaging.calls.filter {
            if case .setNickname = $0 {
                true
            } else {
                false
            }
        }.count
    }

    func testASecondWriteIsRefusedWhileOneIsPending() async throws {
        let profile = try await openProfile(nickname: "Mara")
        profile.beginEditingNickname()
        profile.updateNicknameDraft("Mars")
        XCTAssertFalse(profile.isWritingNickname)
        messaging.holdNextSetNickname()

        let first = profile.saveNickname()
        XCTAssertNotNil(first)
        XCTAssertTrue(profile.isWritingNickname, "nothing marks the sheet busy while the write is pending")
        XCTAssertFalse(profile.canSaveNickname, "Save stays enabled while the write is pending")
        XCTAssertTrue(profile.canRemoveNickname, "Remove disappeared mid-write instead of being disabled")
        let second = profile.saveNickname()
        let removal = profile.removeNickname()
        XCTAssertNil(second, "a pending save was fired again")
        XCTAssertNil(removal, "a removal was fired while a save was pending")
        let reached = expectation(description: "the held write reaches the seam")
        messaging.fulfill(reached) { calls in
            calls.contains(.setNickname(conversationID: ConversationFixture.conversationID, nickname: "Mars"))
        }
        await fulfillment(of: [reached], timeout: 1)
        XCTAssertTrue(profile.isWritingNickname, "the sheet stopped being busy before the write returned")

        // Release BEFORE awaiting the first write: it is parked on the fake's continuation until then.
        messaging.releaseSetNickname()
        await first?.value
        await second?.value
        await removal?.value
        XCTAssertEqual(nicknameWrites, 1, "the seam saw more than one write")
        XCTAssertFalse(profile.isWritingNickname, "the sheet stayed busy after the write landed")
        XCTAssertFalse(profile.isEditingNickname, "the sheet stayed up after a stored save")

        profile.beginEditingNickname()
        profile.updateNicknameDraft("Marsy")
        XCTAssertTrue(profile.canSaveNickname, "Save stayed disabled after the write landed")
        await profile.saveNickname()?.value
        XCTAssertEqual(nicknameWrites, 2)
    }

    func testAFailedWriteLeavesTheSheetWritable() async throws {
        let profile = try await openProfile()
        profile.beginEditingNickname()
        profile.updateNicknameDraft("Mars")
        messaging.failNextSetNickname()

        await profile.saveNickname()?.value
        XCTAssertTrue(profile.nicknameFailed)
        XCTAssertFalse(profile.isWritingNickname, "a failed write left the sheet busy")
        XCTAssertTrue(profile.canSaveNickname, "Save stayed disabled after a failed write")

        let retry = profile.saveNickname()
        XCTAssertNotNil(retry, "the retry after a failed write was refused")
        await retry?.value
        XCTAssertEqual(nicknameWrites, 2)
        XCTAssertFalse(profile.nicknameFailed)
        XCTAssertFalse(profile.isEditingNickname)
    }
}
