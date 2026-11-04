import Foundation
import LibSignalClient
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-18.2-IOS: the contact profile over a real encrypted temp database seeded with the Conversation artboard, the
/// recording messaging fake and Mara's identity written through the real `MsgrSignalProtocolStore`. Every row value
/// is asserted to follow the STORE (a write through storage, observed by the conversation's one snapshot), and every
/// action to go through the existing seam call. Every wait is on the model's observed change or the fake's recorded
/// call, bounded.
@MainActor
final class ContactProfileModelTests: XCTestCase {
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
            .appendingPathComponent("ContactProfileModelTests-\(UUID().uuidString)", isDirectory: true)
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

    /// The conversation started and loaded, and the profile opened from it (the header's production factory).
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

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    private func seedKnownProfile() throws {
        let peers = try PeerProfileStore(database: XCTUnwrap(database))
        try peers.learnProfileKey(aci: ConversationFixture.peerAci, key: Self.profileKey)
        try peers.recordFetch(
            aci: ConversationFixture.peerAci,
            key: Self.profileKey,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        )
        try peers.rememberUsername(aci: ConversationFixture.peerAci, username: XCTUnwrap(Username("mara.42")))
    }

    private func identities() throws -> MsgrSignalProtocolStore {
        try MsgrSignalProtocolStore(database: XCTUnwrap(database), keychain: InMemoryKeychain())
    }

    private func maraAddress() throws -> ProtocolAddress {
        try ProtocolAddress(name: ConversationFixture.peerAci, deviceId: 1)
    }

    // MARK: - Content

    func testTheProfileShowsTheStoredDetailsInTheArtboardsTerms() async throws {
        try seedKnownProfile()
        let profile = try await openProfile()

        await waitUntil("the profile name arrives") { profile.profileName != nil }
        XCTAssertEqual(profile.name, "Mara Okafor")
        XCTAssertEqual(profile.profileName, "Mara Okafor")
        XCTAssertEqual(profile.username, "mara.42")
        XCTAssertEqual(profile.timerValue, "1 week", "the fixture's 1-week timer")
        XCTAssertEqual(profile.verifyValue, "Not verified")
        XCTAssertFalse(profile.isVerified)
        XCTAssertEqual(profile.muteValue, "Off")
        XCTAssertEqual(profile.blockButtonTitle, "Block Mara")
        XCTAssertTrue(profile.canCall, "an accepted, trusted 1:1 chat offers Voice and Video")
        XCTAssertTrue(profile.canChangeTimer)
    }

    func testUnknownProfileNameAndUsernameHideTheirRows() async throws {
        let profile = try await openProfile()

        XCTAssertNil(profile.profileName, "an unshared profile name drew a row")
        XCTAssertNil(profile.username, "an unknown username drew a row")
        XCTAssertEqual(profile.name, "Mara Okafor", "the title still reads the conversation title")
    }

    func testTheTimerRowFollowsTheStoredTimer() async throws {
        let profile = try await openProfile()
        XCTAssertEqual(profile.timerValue, "1 week")

        try XCTUnwrap(messages).setLocalTimer(
            conversationID: ConversationFixture.conversationID,
            seconds: 0,
            timestamp: 1
        )

        await waitUntil("the row reads Off") { profile.timerValue == "Off" }
    }

    /// The Timer screen pushed from the profile goes Back to the profile, so its Back says so to VoiceOver (the
    /// conversation's own Timer keeps "Back to conversation").
    func testTheTimerScreenItPushesSaysBackToContactProfile() async throws {
        let profile = try await openProfile()

        XCTAssertEqual(profile.makeTimerModel().backLabel, "Back to contact profile")
        XCTAssertEqual(try XCTUnwrap(conversation).makeTimerModel().backLabel, "Back to conversation")
    }

    /// Pushing the profile fires the conversation screen's `onDisappear` (which stops its observation); the profile's
    /// own appearance restarts it, so a store write still redraws the rows. Leaving for a screen it pushes stops it
    /// again, and coming back restarts it.
    func testTheProfileKeepsTheConversationObservedAfterThePushStoppedIt() async throws {
        let profile = try await openProfile()
        let conversation = try XCTUnwrap(conversation)
        let id = ConversationFixture.conversationID

        conversation.screenDisappeared()
        profile.screenAppeared()
        try XCTUnwrap(messages).setMuted(true, conversationID: id)
        await waitUntil("the row reads On after the push") { profile.muteValue == "On" }

        profile.screenDisappeared()
        try XCTUnwrap(messages).setMuted(false, conversationID: id)
        profile.screenAppeared()
        await waitUntil("the row reads Off on return") { profile.muteValue == "Off" }
    }

    // MARK: - Mute notifications

    func testMuteGoesThroughTheSeamAndTheRowFollowsTheStoreNotALocalToggle() async throws {
        let profile = try await openProfile()
        let id = ConversationFixture.conversationID

        profile.toggleMute()
        await waitForCalls("mute") { $0.contains(.setMuted(conversationID: id, muted: true)) }
        XCTAssertEqual(profile.muteValue, "Off", "the row flipped before the store did")

        // What the live seam does: store the flag. The observed snapshot redraws the row.
        try XCTUnwrap(messages).setMuted(true, conversationID: id)
        await waitUntil("the row reads On") { profile.muteValue == "On" }

        profile.toggleMute()
        await waitForCalls("unmute") { $0.contains(.setMuted(conversationID: id, muted: false)) }
        XCTAssertFalse(profile.muteFailed)
    }

    func testAMuteThatCannotBeSavedSaysSo() async throws {
        let profile = try await openProfile()
        messaging.failNextSetMuted()

        await profile.toggleMute().value

        XCTAssertTrue(profile.muteFailed)
        XCTAssertEqual(profile.muteValue, "Off")
        await profile.toggleMute().value
        XCTAssertFalse(profile.muteFailed, "the next write did not clear the failure")
    }

    // MARK: - Block

    func testBlockAsksFirstThenRunsTheExistingBlockFlowExactlyOnce() async throws {
        let profile = try await openProfile()

        profile.blockButtonTapped()
        XCTAssertTrue(profile.isConfirmingBlock, "Block did not ask first")
        profile.cancelBlock()
        XCTAssertFalse(profile.isConfirmingBlock)
        XCTAssertFalse(messaging.calls.contains(.block), "Cancel blocked")

        profile.blockButtonTapped()
        profile.confirmBlock()
        await waitForCalls("block") { $0.contains(.block) }
        XCTAssertEqual(messaging.calls.filter { $0 == .block }.count, 1, "the block flow ran more than once")
        XCTAssertEqual(profile.blockButtonTitle, "Block Mara", "the button relabelled before the store changed")

        // What LiveConversationMessaging does after the PUT answered 2xx.
        try ConversationStore(database: XCTUnwrap(database))
            .setBlocked(true, conversationID: ConversationFixture.conversationID)
        await waitUntil("the button reads Unblock Mara") { profile.blockButtonTitle == "Unblock Mara" }
        XCTAssertFalse(profile.canCall, "a blocked peer can still be called")
        XCTAssertFalse(profile.canChangeTimer, "a blocked peer's timer can still be changed")

        profile.blockButtonTapped()
        XCTAssertFalse(profile.isConfirmingBlock, "Unblock asked for a confirmation")
        await waitForCalls("unblock") { $0.contains(.unblock) }
    }

    // MARK: - Calls and safety numbers

    func testVoiceAndVideoUseTheHeadersGateAndAreDisabledUnderAChangedSafetyNumber() async throws {
        let profile = try await openProfile()
        let id = ConversationFixture.conversationID
        profile.startVoiceCall()
        profile.startVideoCall()
        await waitForCalls("both calls") {
            $0.contains(.voiceCall(conversationID: id)) && $0.contains(.videoCall(conversationID: id))
        }

        let store = try identities()
        let address = try maraAddress()
        _ = try store.saveIdentity(IdentityKeyPair.generate().identityKey, for: address, context: NullContext())
        _ = try store.saveIdentity(IdentityKeyPair.generate().identityKey, for: address, context: NullContext())
        let conversation = try XCTUnwrap(conversation)
        await waitUntil("the changed safety number blocks the chat") { conversation.isSendBlocked }

        XCTAssertFalse(profile.canCall)
        XCTAssertEqual(profile.canCall, conversation.canStartVoiceCall, "the profile's gate is not the header's")
        let before = messaging.calls.count
        profile.startVoiceCall()
        profile.startVideoCall()
        XCTAssertEqual(messaging.calls.count, before, "a call was placed past the changed-safety-number gate")
    }

    func testTheVerifyRowAndTitleCheckFollowTheStoredVerifiedFlag() async throws {
        _ = try identities().saveIdentity(
            IdentityKeyPair.generate().identityKey,
            for: maraAddress(),
            context: NullContext()
        )
        let profile = try await openProfile()
        XCTAssertEqual(profile.verifyValue, "Not verified")

        // What the Verify screen's Mark as verified writes.
        try SafetyNumberStore(database: XCTUnwrap(database), keychain: InMemoryKeychain())
            .setVerified(true, conversationID: ConversationFixture.conversationID)

        await waitUntil("the row reads Verified") { profile.verifyValue == "Verified" }
        XCTAssertTrue(profile.isVerified, "the title's check is not drawn")
    }
}
