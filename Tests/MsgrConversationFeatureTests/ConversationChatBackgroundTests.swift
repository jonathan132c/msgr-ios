import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-29.2-IOS: the change-chat-background flow over a real encrypted temp database seeded with the Conversation
/// artboard and the recording messaging fake. Choose photo and Remove photo must REACH the seam with the picked bytes /
/// nil (the signal the shell's metadata-stripping write depends on), the screen must draw the STORED background (a
/// write through storage, observed by the conversation's one snapshot) rather than a local copy, and Remove is offered
/// only while one is stored. Every wait is on the fake's recorded call or the model's observed change, bounded.
@MainActor
final class ConversationChatBackgroundTests: XCTestCase {
    private static let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x10, 0x20, 0xFF, 0xD9])

    private var directory: URL?
    private var messages: MessageStore?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationChatBackgroundTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Calendar(identifier: .gregorian)
        )
        self.messages = messages
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openConversation() async throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging
        )
        self.model = model
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        return model
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 5)
    }

    func testANewConversationHasTheDefaultBackgroundAndNoRemove() async throws {
        let model = try await openConversation()

        XCTAssertNil(model.chatBackground)
        XCTAssertFalse(model.canRemoveChatBackground, "Remove photo offered with no photo set")
        XCTAssertFalse(model.isChatBackgroundFlowPresented)
    }

    func testBothEntryPointsOpenTheFlow() async throws {
        let model = try await openConversation()

        model.presentChatBackgroundFlow()

        XCTAssertTrue(model.isChatBackgroundFlowPresented)
    }

    func testChoosingAPhotoSendsItsBytesThroughTheSeamAndClosesTheFlow() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        model.presentChatBackgroundFlow()

        model.setChatBackground(Self.photo)

        XCTAssertFalse(model.isChatBackgroundFlowPresented, "the flow stayed up after the pick")
        await waitForCalls("the pick reaches the seam") {
            $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
        }
        XCTAssertNil(model.chatBackground, "the screen drew the photo before the store held it")
    }

    func testTheScreenDrawsTheStoredBackgroundAndOffersRemove() async throws {
        let model = try await openConversation()

        // What the live seam does: store the (stripped) photo. The observed snapshot redraws the screen.
        try XCTUnwrap(messages).setChatBackground(Self.photo, conversationID: ConversationFixture.conversationID)

        await waitUntil("the stored photo arrives") { model.chatBackground == Self.photo }
        XCTAssertTrue(model.canRemoveChatBackground)
    }

    func testRemoveSendsNilThroughTheSeamAndTheDefaultReturnsWithTheStore() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        try XCTUnwrap(messages).setChatBackground(Self.photo, conversationID: id)
        await waitUntil("the stored photo arrives") { model.chatBackground != nil }

        model.removeChatBackground()

        await waitForCalls("remove reaches the seam as nil") {
            $0.contains(.setChatBackground(conversationID: id, imageData: nil))
        }
        try XCTUnwrap(messages).setChatBackground(nil, conversationID: id)
        await waitUntil("the default background returns") { model.chatBackground == nil }
        XCTAssertFalse(model.canRemoveChatBackground)
    }

    func testAWriteThatFailsSaysSo() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        messaging.failNextSetChatBackground()

        model.setChatBackground(Self.photo)

        await waitForCalls("the failing write was attempted") {
            $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
        }
        await waitUntil("the failure is shown") { model.interactionFailed }
        XCTAssertNil(model.chatBackground)
    }

    func testAPickerThatReturnsNoPhotoShowsFailure() async throws {
        try await assertAPickerFailure { nil }
    }

    func testAPickerThatThrowsShowsFailure() async throws {
        try await assertAPickerFailure { throw CocoaError(.fileReadUnknown) }
    }

    private func assertAPickerFailure(_ load: () async throws -> Data?) async throws {
        let model = try await openConversation()
        model.presentChatBackgroundFlow()

        await model.loadChatBackground(load)

        XCTAssertTrue(model.interactionFailed, "a photo that did not load was a silent no-op")
        XCTAssertFalse(
            messaging.calls.contains {
                if case .setChatBackground = $0 {
                    true
                } else {
                    false
                }
            },
            "a failed load wrote a background"
        )
    }
}
