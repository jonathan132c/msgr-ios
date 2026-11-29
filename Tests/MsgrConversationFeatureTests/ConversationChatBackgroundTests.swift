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
    private var conversations: ConversationStore?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let changes = ChatBackgroundChanges()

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
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seed(
            conversations: conversations,
            messages: messages,
            calendar: Calendar(identifier: .gregorian)
        )
        self.messages = messages
        self.conversations = conversations
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openConversation(id: String = ConversationFixture.conversationID) async throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let model = ConversationModel(
            conversationID: id,
            makeStore: { messages },
            messaging: messaging,
            chatBackgroundChanges: changes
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

        try XCTUnwrap(model.chatBackgroundAction)()

        XCTAssertTrue(model.isChatBackgroundFlowPresented)
    }

    func testBlockingAChatKeepsTheBackgroundControls() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        try XCTUnwrap(messages).setChatBackground(Self.photo, conversationID: id)
        try XCTUnwrap(conversations).setBlocked(true, conversationID: id)
        await waitUntil("the blocked chat shows its existing background") {
            model.composerMode == .blocked && model.canRemoveChatBackground
        }

        try XCTUnwrap(model.chatBackgroundAction)()

        XCTAssertTrue(model.isChatBackgroundFlowPresented)
        XCTAssertTrue(model.canRemoveChatBackground)
    }

    func testAnOlderPickerFailureDoesNotOverrideRemove() async throws {
        let model = try await openConversation()
        let (pending, finish) = try await holdPicker(on: model)
        model.removeChatBackground()
        finish.resume(returning: nil)
        await pending.value
        await waitForRemoval()

        XCTAssertFalse(model.interactionFailed)
    }

    func testAnOlderPickerSuccessDoesNotOverrideRemove() async throws {
        let model = try await openConversation()
        let (pending, finish) = try await holdPicker(on: model)
        model.removeChatBackground()
        finish.resume(returning: Self.photo)
        await pending.value
        await waitForRemoval()

        XCTAssertFalse(messaging.calls.contains(
            .setChatBackground(conversationID: ConversationFixture.conversationID, imageData: Self.photo)
        ))
    }

    func testAPickerFromThePreviousScreenDoesNotUndoRemove() async throws {
        let previous = try await openConversation()
        let (pending, finish) = try await holdPicker(on: previous)
        previous.stop()
        let reopened = try await openConversation()
        reopened.removeChatBackground()
        await waitForRemoval()
        finish.resume(returning: Self.photo)
        await pending.value

        XCTAssertFalse(messaging.calls.contains(
            .setChatBackground(conversationID: ConversationFixture.conversationID, imageData: Self.photo)
        ), "the previous screen's picker wrote a photo after Remove")
    }

    func testAPickerFinishesAfterTheConversationScreenIsReleased() async throws {
        let (pending, finish) = try await holdPicker(on: openConversation())
        let isModelReleased = { [weak model] in model == nil }
        model?.stop()
        model = nil
        XCTAssertTrue(isModelReleased(), "the closed conversation screen still owns its model")

        finish.resume(returning: Self.photo)
        await pending.value

        XCTAssertTrue(messaging.calls.contains(
            .setChatBackground(conversationID: ConversationFixture.conversationID, imageData: Self.photo)
        ), "leaving the conversation discarded the selected photo")
    }

    func testQueuedRemoveFinishesBeforeAReopenedConversationLoadsANewPhoto() async throws {
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let photo = Self.photo
        await messaging.chatBackgroundWriteGate.hold(photo, until: held)
        let id = ConversationFixture.conversationID
        let previous = try await openConversation()
        let inFlight = previous.loadChatBackground { photo }
        await waitForCalls("the first photo write is in flight") {
            $0.contains(.setChatBackground(conversationID: id, imageData: photo))
        }

        previous.removeChatBackground()
        previous.stop()
        let reopened = try await openConversation()
        let newerPhoto = Data([2])
        let newer = reopened.loadChatBackground {
            XCTAssertTrue(self.messaging.calls.contains(.setChatBackground(conversationID: id, imageData: nil)))
            return newerPhoto
        }
        release.finish()
        await inFlight.value
        await newer.value
        await waitForCalls("the new photo reaches storage after Remove") {
            $0.contains(.setChatBackground(conversationID: id, imageData: newerPhoto))
        }
    }

    func testAnOlderSelectionDoesNotOverrideANewerSelection() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        let (pending, finish) = try await holdPicker(on: model)
        let newerPhoto = Data([2])
        let newer = model.loadChatBackground { newerPhoto }
        await waitForCalls("the newer selection reaches storage while the older picker is held") {
            $0.contains(.setChatBackground(conversationID: id, imageData: newerPhoto))
        }
        finish.resume(returning: Self.photo)
        await pending.value
        await newer.value

        XCTAssertFalse(messaging.calls.contains(.setChatBackground(conversationID: id, imageData: Self.photo)))
    }

    func testAPendingMessageRequestOffersTheBackgroundControls() async throws {
        let outcome = try XCTUnwrap(messages).apply(
            .text(timestamp: 10, body: "hey", quote: nil),
            guid: "stranger-1",
            sourceAci: "3d2c1b0a-9e8f-4a7b-8c6d-5e4f3a2b1c0d",
            sourceDeviceId: 1,
            receivedAt: 11
        )
        guard case let .storedText(_, id) = outcome else {
            XCTFail("the fixture did not create a pending conversation")
            return
        }
        let model = try await openConversation(id: id)
        XCTAssertEqual(model.composerMode, .messageRequest)

        try XCTUnwrap(model.chatBackgroundAction)()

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

    private func assertAPickerFailure(_ load: @escaping @MainActor () async throws -> Data?) async throws {
        let model = try await openConversation()
        model.presentChatBackgroundFlow()

        await model.loadChatBackground(load).value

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

private extension ConversationChatBackgroundTests {
    func waitForRemoval() async {
        let id = ConversationFixture.conversationID
        await waitForCalls("remove reaches storage") {
            $0.contains(.setChatBackground(conversationID: id, imageData: nil))
        }
    }

    func holdPicker(
        on model: ConversationModel
    ) async throws -> (Task<Void, Never>, CheckedContinuation<Data?, Never>) {
        let started = expectation(description: "the photo load starts")
        var finish: CheckedContinuation<Data?, Never>?
        let pending = model.loadChatBackground {
            await withCheckedContinuation {
                finish = $0
                started.fulfill()
            }
        }
        await fulfillment(of: [started], timeout: 5)
        return try (pending, XCTUnwrap(finish))
    }
}
