import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-22.4-IOS: the signal, not just the handler. Live delivery's `EnvelopeProcessor` must feed the SAME typing state
/// the Chats tab's seam reads — the processor's `typing` is optional (nil in the Notification Service Extension), so an
/// unwired one would leave every chat row silently never typing. Also pins the seam's preference gate and names on the
/// production path.
final class ChatListTypingWiringTests: XCTestCase {
    private func environment(_ fixture: ShellFixture) -> AppEnvironment {
        AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
    }

    /// The seam's first update after the given typing is in place.
    private func firstUpdate(_ seam: LiveChatListTyping) async -> [String: ChatListTypers]? {
        var updates = seam.typingUpdates().makeAsyncIterator()
        return await updates.next()
    }

    func testLiveDeliveryFeedsTheTypingStateTheChatsTabReads() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})

        let parts = try environment.makeDeliveryParts(
            hooks: hooks,
            client: fixture.server.client,
            credential: fixture.credential
        )
        let fed = await parts.coordinator.processor.typing
        let read = environment.makeChatListTyping().state

        XCTAssertNotNil(fed, "live delivery's processor feeds no typing state: the chat list would never type")
        XCTAssertTrue(fed === environment.typing, "live delivery feeds another typing state than the process's one")
        XCTAssertTrue(read === environment.typing, "the Chats tab reads another typing state than delivery feeds")
    }

    func testTheSeamCarriesWhatTheStateHoldsWhileTypingIndicatorsIsOn() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        await environment.typing.started(conversationID: "mara-okafor", aci: "11111111-1111-4111-8111-111111111111")

        let update = await firstUpdate(environment.makeChatListTyping())

        XCTAssertEqual(update?["mara-okafor"]?.count, 1)
    }

    func testTypingIndicatorsOffHidesEveryEntryThroughTheProductionSeam() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        var preferences = environment.preferences.current()
        preferences.typingIndicators = false
        try environment.preferences.save(preferences)
        await environment.typing.started(conversationID: "mara-okafor", aci: "11111111-1111-4111-8111-111111111111")

        let update = await firstUpdate(environment.makeChatListTyping())

        XCTAssertEqual(update, [:], "typing showed with the Typing indicators preference off")
    }

    /// Task 2's ONE state: the production conversation screen reads the very `TypingState` delivery feeds and the
    /// Chats tab reads — not a second stored copy.
    @MainActor
    func testTheConversationScreenReadsTheSameTypingStateAsTheChatsTab() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)

        let model = environment.makeConversation(conversationID: "mara-okafor", credential: fixture.credential)
        let seam = try XCTUnwrap(
            model.typingSource as? LiveConversationTyping,
            "the production conversation screen reads no shared typing state"
        )

        XCTAssertTrue(seam.state === environment.typing, "the conversation screen reads another typing state")
        XCTAssertTrue(seam.state === environment.makeChatListTyping().state)
    }

    func testTheConversationSeamCarriesOnlyThatConversationsTypersWhateverThePreference() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = environment(fixture)
        var preferences = environment.preferences.current()
        preferences.typingIndicators = false
        try environment.preferences.save(preferences)
        await environment.typing.started(conversationID: "group", aci: "11111111-1111-4111-8111-111111111111")
        await environment.typing.started(conversationID: "other", aci: "22222222-2222-4222-8222-222222222222")

        var updates = environment.makeConversationTyping().typingUpdates(conversationID: "group").makeAsyncIterator()
        let update = await updates.next()

        XCTAssertEqual(update??.firstNames, ["Unknown"], "MSGR-4.8-IOS: incoming typing stays displayed in the chat")
    }

    /// AC5 receipt `prove-suppressed-rows` (exit 1): this suite's xctest process died with signal 11 AFTER
    /// testTypingIndicatorsOffHidesEveryEntryThroughTheProductionSeam passed. The seam then fed its stream from a
    /// detached task that could still be reading the preference (the store) after the test had read its one update
    /// and removed the fixture. The seam is now consumer-driven: the preference is read once per update the consumer
    /// ASKS for, and a change nobody asks about reads nothing.
    func testTheSeamReadsThePreferenceOnlyForTheUpdatesItsConsumerAsksFor() async {
        let state = TypingState(now: { Date(timeIntervalSince1970: 0) }, sleep: { _ in })
        let reads = ReadCounter()
        let seam = LiveChatListTyping(
            state: state,
            typingIndicators: {
                reads.increment()
                return true
            },
            memberName: { _, _ in nil }
        )
        await state.started(conversationID: "mara-okafor", aci: "11111111-1111-4111-8111-111111111111")
        await state.started(conversationID: "jonas-reyes", aci: "22222222-2222-4222-8222-222222222222")

        var updates = seam.typingUpdates().makeAsyncIterator()
        let first = await updates.next()
        await state.started(conversationID: "priya-lal", aci: "33333333-3333-4333-8333-333333333333")

        XCTAssertEqual(first?.keys.sorted(), ["jonas-reyes", "mara-okafor"])
        XCTAssertEqual(reads.value, 1, "the seam read the store for an update nobody asked for")
        let second = await updates.next()
        XCTAssertEqual(second?.keys.sorted(), ["jonas-reyes", "mara-okafor", "priya-lal"])
        XCTAssertEqual(reads.value, 2)
    }

    func testTypersBecomeFirstNamesInStartOrderAndUnknownWithoutAName() {
        let names = ["a": "Ines Duarte", "b": "Jonas Reyes"]
        let typers = LiveChatListTyping.typers(
            ["group": ["a", "b", "c"], "empty": []],
            indicatorsOn: true,
            memberName: { _, aci in names[aci] }
        )

        XCTAssertEqual(typers, ["group": ChatListTypers(firstNames: ["Ines", "Jonas", "Unknown"])])
        XCTAssertEqual(
            LiveChatListTyping.typers(["group": ["a"]], indicatorsOn: false, memberName: { _, _ in "Ines" }),
            [:]
        )
    }
}

/// A thread-safe count of the seam's preference reads.
private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}
