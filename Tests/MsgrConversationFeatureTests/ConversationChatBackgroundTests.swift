import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-29.2-IOS: the change-chat-background flow over a real encrypted temp database seeded with the Conversation
/// artboard and the recording messaging fake. Choose photo and Remove photo must REACH the seam with the picked bytes /
/// nil (the signal the shell's metadata-stripping write depends on), the screen must draw the STORED background (a
/// write through storage, observed by the conversation's one snapshot) rather than a local copy, and Remove is offered
/// for a stored or pending photo. Every wait is on the fake's recorded call or the model's observed change, bounded.
@MainActor
final class ConversationChatBackgroundTests: XCTestCase {
    static let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x10, 0x20, 0xFF, 0xD9])

    private var directory: URL?
    private(set) var messages: MessageStore?
    private(set) var conversations: ConversationStore?
    private var model: ConversationModel?
    let messaging = RecordingMessaging()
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

    func testANewConversationHasTheDefaultBackgroundAndNoRemove() async throws {
        let model = try await openConversation()

        XCTAssertNil(model.chatBackground)
        XCTAssertFalse(model.canRemoveChatBackground, "Remove photo offered with no photo set")
        XCTAssertFalse(model.isChatBackgroundFlowPresented)
    }

    func testAnOlderPickerFailureDoesNotOverrideRemove() async throws {
        let model = try await openConversation()
        let (pending, finish) = try await holdPicker(on: model)
        model.removeChatBackground()
        finish.resume(returning: nil)
        await pending.value
        await waitForRemoval()

        XCTAssertFalse(model.chatBackgroundFailed)
    }

    func testAnOlderPickerSuccessDoesNotOverrideRemove() async throws {
        let model = try await openConversation()
        let (pending, finish) = try await holdPicker(on: model)
        XCTAssertTrue(model.canRemoveChatBackground, "The first pick must offer Remove while its download is pending")
        model.removeChatBackground()
        try finish.resume(returning: Self.file(Self.photo))
        await pending.value
        await waitForRemoval()
        await waitUntil("Remove finishes and restores the default controls") { !model.canRemoveChatBackground }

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
        try finish.resume(returning: Self.file(Self.photo))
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

        try finish.resume(returning: Self.file(Self.photo))
        await pending.value

        XCTAssertTrue(messaging.calls.contains(
            .setChatBackground(conversationID: ConversationFixture.conversationID, imageData: Self.photo)
        ), "leaving the conversation discarded the selected photo")
    }

    func testReopenedConversationReceivesPendingPickerFailure() async throws {
        let (pending, finish) = try await holdPicker(on: openConversation())
        let isReleased = { [weak model] in model == nil }
        model?.stop()
        model = nil
        XCTAssertTrue(isReleased())
        let reopened = try await openConversation()
        XCTAssertTrue(reopened.isChatBackgroundLoading)

        finish.resume(returning: nil)
        await pending.value
        await waitUntil("the reopened conversation shows the failed pick") { reopened.chatBackgroundFailed }
        XCTAssertFalse(reopened.isChatBackgroundLoading)

        reopened.stop()
        let next = try await openConversation()
        XCTAssertFalse(next.chatBackgroundFailed, "the failure was shown twice")
    }

    func testFailureWhileClosedWaitsForTheMatchingConversation() async throws {
        let (pending, finish) = try await holdPicker(on: openConversation())
        model?.stop()
        model = nil
        finish.resume(returning: nil)
        await pending.value

        let otherID = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let other = try await openConversation(id: otherID)
        XCTAssertFalse(other.chatBackgroundFailed)
        other.stop()
        let reopened = try await openConversation()
        XCTAssertTrue(reopened.chatBackgroundFailed)
        reopened.stop()
        let next = try await openConversation()
        XCTAssertFalse(next.chatBackgroundFailed)
    }

    func testQueuedRemoveFinishesBeforeAReopenedConversationLoadsANewPhoto() async throws {
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let photo = Self.photo
        await messaging.chatBackgroundWriteGate.hold(photo, until: held)
        let id = ConversationFixture.conversationID
        let previous = try await openConversation()
        let inFlight = previous.loadChatBackground { try Self.file(photo) }
        await waitForCalls("the first photo write is in flight") {
            $0.contains(.setChatBackground(conversationID: id, imageData: photo))
        }

        previous.removeChatBackground()
        XCTAssertTrue(previous.isChatBackgroundLoading, "A removal queued behind the held write must show progress")
        previous.stop()
        let reopened = try await openConversation()
        XCTAssertTrue(reopened.isChatBackgroundLoading, "The reopened conversation must show the queued removal")
        let newerPhoto = Data([2])
        let newer = reopened.loadChatBackground {
            XCTAssertTrue(self.messaging.calls.contains(.setChatBackground(conversationID: id, imageData: nil)))
            return try Self.file(newerPhoto)
        }
        release.finish()
        await inFlight.value
        await newer.value
        await waitForCalls("the new photo reaches storage after Remove") {
            $0.contains(.setChatBackground(conversationID: id, imageData: newerPhoto))
        }
        XCTAssertFalse(reopened.isChatBackgroundLoading)
    }

    func testAnOlderSelectionDoesNotOverrideANewerSelection() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        let (pending, finish) = try await holdPicker(on: model)
        let newerPhoto = Data([2])
        let newer = model.loadChatBackground { try Self.file(newerPhoto) }
        await waitForCalls("the newer selection reaches storage while the older picker is held") {
            $0.contains(.setChatBackground(conversationID: id, imageData: newerPhoto))
        }
        try finish.resume(returning: Self.file(Self.photo))
        await pending.value
        await newer.value

        XCTAssertFalse(messaging.calls.contains(.setChatBackground(conversationID: id, imageData: Self.photo)))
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

        model.loadChatBackground { try Self.file(Self.photo) }

        await waitForCalls("the failing write was attempted") {
            $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
        }
        await waitUntil("the failure is shown next to the header") { model.chatBackgroundFailed }
        XCTAssertFalse(model.interactionFailed, "a background write failure reached the message-list failure row")
        XCTAssertNil(model.chatBackground)
    }

    func testAPickerThatReturnsNoPhotoShowsFailure() async throws {
        try await assertAPickerFailure { nil }
    }

    func testAPickerThatThrowsShowsFailure() async throws {
        try await assertAPickerFailure { throw CocoaError(.fileReadUnknown) }
    }
}

extension ConversationChatBackgroundTests {
    func openConversation(id: String = ConversationFixture.conversationID) async throws -> ConversationModel {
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

    func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 5)
    }
}

extension ConversationChatBackgroundTests {
    func assertAPickerFailure(
        _ load: @escaping @MainActor () async throws -> ChatBackgroundFile?
    ) async throws {
        let model = try await openConversation()
        model.presentChatBackgroundFlow()

        await model.loadChatBackground(load).value

        XCTAssertTrue(model.chatBackgroundFailed, "a photo that did not load was a silent no-op")
        XCTAssertFalse(model.interactionFailed, "a background load failure reached the message-list failure row")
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

    static func file(_ bytes: Data) throws -> ChatBackgroundFile {
        let pickerURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pickerURL) }
        try bytes.write(to: pickerURL)
        return try ChatBackgroundFile(opening: pickerURL)
    }

    func waitForRemoval() async {
        let id = ConversationFixture.conversationID
        await waitForCalls("remove reaches storage") {
            $0.contains(.setChatBackground(conversationID: id, imageData: nil))
        }
    }

    func holdPicker(
        on model: ConversationModel
    ) async throws -> (Task<Void, Never>, CheckedContinuation<ChatBackgroundFile?, Never>) {
        let started = expectation(description: "the photo load starts")
        var finish: CheckedContinuation<ChatBackgroundFile?, Never>?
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
