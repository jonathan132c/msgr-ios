import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-33.10-IOS: the contact profile's "Require screenshot blocking" switch over a real encrypted temp database
/// seeded with the Conversation artboard and the recording messaging fake. The switch follows the STORED requirement,
/// is optimistic while the policy is in flight, reverts when the send fails before anything is stored, and is
/// disabled — with no seam call — in a pending request or a blocked chat, like Disappearing messages.
@MainActor
final class ContactProfileScreenshotPolicyTests: XCTestCase {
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
            .appendingPathComponent("ContactProfileScreenshotPolicyTests-\(UUID().uuidString)", isDirectory: true)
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
        return conversation.makeContactProfileModel()
    }

    func testTheSwitchFollowsTheStoredRequirement() async throws {
        let profile = try await openProfile()
        XCTAssertFalse(profile.screenshotToggleOn)
        XCTAssertTrue(profile.canChangeScreenshotRequirement)

        try XCTUnwrap(messages).setOwnScreenshotRequirement(
            conversationID: ConversationFixture.conversationID, on: true, timestamp: 10
        )

        await waitUntil("the stored requirement reaches the profile") { profile.screenshotToggleOn }
        XCTAssertEqual(ContactProfilePresenter.screenshotRequirementTitle, "Require screenshot blocking")
        XCTAssertEqual(
            ContactProfilePresenter.screenshotRequirementFootnote,
            "People whose device allows screenshots can't open this chat until they turn on Block screenshots."
        )
        XCTAssertEqual(
            ContactProfilePresenter.screenshotRequirementIdentifier, "contact-profile-screenshot-requirement"
        )
    }

    func testTheSwitchIsOptimisticInFlightAndRevertsWhenNothingWasStored() async throws {
        let profile = try await openProfile()
        let gate = DisbandGate()
        messaging.holdSetScreenshotRequirement(at: gate)

        let task = profile.setScreenshotRequirement(true)
        await gate.waitForArrival()
        XCTAssertTrue(profile.screenshotToggleOn, "the switch did not show the requested value in flight")
        await gate.release()
        await task?.value

        XCTAssertEqual(
            messaging.screenshotRequirement.calls,
            [ScreenshotRequirementCall(conversationID: ConversationFixture.conversationID, on: true)]
        )
        XCTAssertFalse(profile.screenshotToggleOn, "the fake stored nothing, so the switch must follow the store")
        XCTAssertFalse(profile.screenshotFailed)
    }

    func testAFailedSendIsShownAndTheSwitchStillFollowsTheStore() async throws {
        let profile = try await openProfile()
        messaging.failNextSetScreenshotRequirement()

        await profile.setScreenshotRequirement(true)?.value

        XCTAssertTrue(profile.screenshotFailed)
        XCTAssertFalse(profile.screenshotToggleOn)
        await profile.setScreenshotRequirement(false)?.value
        XCTAssertFalse(profile.screenshotFailed, "the next change must clear the failure")
    }

    func testABlockedChatDisablesTheSwitchWithoutASeamCall() async throws {
        let profile = try await openProfile()
        try ConversationStore(database: XCTUnwrap(database))
            .setBlocked(true, conversationID: ConversationFixture.conversationID)
        await waitUntil("the block reaches the profile") { profile.details.isBlocked }

        XCTAssertFalse(profile.canChangeScreenshotRequirement)
        XCTAssertNil(profile.setScreenshotRequirement(true))
        XCTAssertEqual(messaging.screenshotRequirement.calls, [], "a blocked chat reached the seam")
    }
}
