import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-8.3-IOS: the header's Voice call is offered — and reaches the messaging seam — only in an accepted, unblocked,
/// trusted 1:1 chat; never in a group, a pending message request or a blocked chat. Over a real encrypted temp database
/// and the recording messaging fake; every wait is on the model's own observed change, bounded.
/// MSGR-8.4-IOS: Video call is offered exactly where Voice call is and reaches the seam as its own `startVideoCall`.
@MainActor
final class ConversationModelCallTests: XCTestCase {
    private static let stranger = "3d2c1b0a-9e8f-4a7b-8c6d-5e4f3a2b1c0d"

    private var directory: URL?
    private var messages: MessageStore?
    private var conversations: ConversationStore?
    private let messaging = RecordingMessaging()
    private var models: [ConversationModel] = []

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelCallTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        try ConversationFixture.seed(conversations: conversations, messages: messages, calendar: calendar)
        try GroupInfoFixture.seed(
            groups: GroupStore(database: database),
            conversations: conversations,
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        self.messages = messages
        self.conversations = conversations
    }

    override func tearDown() async throws {
        models.forEach { $0.stop() }
        models = []
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started(_ conversationID: String) async throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let model = ConversationModel(conversationID: conversationID, makeStore: { messages }, messaging: messaging)
        models.append(model)
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        return model
    }

    func testVoiceCallInAnAcceptedOneToOneChatGoesThroughTheSeam() async throws {
        let model = try await started(ConversationFixture.conversationID)

        XCTAssertTrue(model.canStartVoiceCall)
        let placed = await model.startVoiceCall()

        XCTAssertTrue(placed)
        XCTAssertEqual(messaging.calls, [.voiceCall(conversationID: ConversationFixture.conversationID)])
    }

    func testNoVoiceCallInAGroup() async throws {
        let model = try await started(GroupInfoFixture.conversationID)

        XCTAssertTrue(model.isGroup)
        XCTAssertFalse(model.canStartVoiceCall)
        let placed = await model.startVoiceCall()

        XCTAssertFalse(placed)
        XCTAssertFalse(messaging.calls.contains(.voiceCall(conversationID: GroupInfoFixture.conversationID)))
    }

    func testNoVoiceCallInAPendingRequestOrABlockedChat() async throws {
        let outcome = try XCTUnwrap(messages).apply(
            .text(timestamp: 10, body: "hey", quote: nil),
            guid: "stranger-1",
            sourceAci: Self.stranger,
            sourceDeviceId: 1,
            receivedAt: 11
        )
        guard case let .storedText(_, request) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        let pending = try await started(request)
        XCTAssertEqual(pending.composerMode, .messageRequest)
        XCTAssertFalse(pending.canStartVoiceCall)
        _ = await pending.startVoiceCall()

        let accepted = try await started(ConversationFixture.conversationID)
        try XCTUnwrap(conversations).setBlocked(true, conversationID: ConversationFixture.conversationID)
        await waitUntil("blocked") { accepted.composerMode == .blocked }
        XCTAssertFalse(accepted.canStartVoiceCall)
        _ = await accepted.startVoiceCall()

        XCTAssertFalse(messaging.calls.contains {
            if case .voiceCall = $0 {
                true
            } else {
                false
            }
        }, "a call reached the seam from a request or a blocked chat")
    }

    // MARK: MSGR-8.4-IOS

    func testVideoCallInAnAcceptedOneToOneChatGoesThroughTheSeam() async throws {
        let model = try await started(ConversationFixture.conversationID)

        XCTAssertTrue(model.canStartVideoCall)
        XCTAssertNotNil(model.videoCallAction, "the header's Video call is disabled in an accepted 1:1 chat")
        let placed = await model.startVideoCall()

        XCTAssertTrue(placed)
        XCTAssertEqual(messaging.calls, [.videoCall(conversationID: ConversationFixture.conversationID)])
    }

    func testNoVideoCallInAGroupOrABlockedChat() async throws {
        let group = try await started(GroupInfoFixture.conversationID)
        XCTAssertFalse(group.canStartVideoCall)
        XCTAssertNil(group.videoCallAction)
        _ = await group.startVideoCall()

        let accepted = try await started(ConversationFixture.conversationID)
        try XCTUnwrap(conversations).setBlocked(true, conversationID: ConversationFixture.conversationID)
        await waitUntil("blocked") { accepted.composerMode == .blocked }
        XCTAssertFalse(accepted.canStartVideoCall)
        XCTAssertNil(accepted.videoCallAction)
        _ = await accepted.startVideoCall()

        XCTAssertFalse(messaging.calls.contains {
            if case .videoCall = $0 {
                true
            } else {
                false
            }
        }, "a video call reached the seam from a group or a blocked chat")
    }
}
