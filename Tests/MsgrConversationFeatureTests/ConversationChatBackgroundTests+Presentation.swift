@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

extension ConversationChatBackgroundTests {
    func testOverflowPresentsThePlatformBackgroundControls() async throws {
        let model = try await openConversation()

        try XCTUnwrap(model.chatBackgroundAction)()

        assertOverflowPresentation(model)
    }

    #if DEBUG && !os(iOS)
        func testChoosePhotoAppliesInstalledFixtureWithoutAPicker() async throws {
            let model = try await openConversation()
            let id = ConversationFixture.conversationID
            let previous = ChatBackgroundUITestPick.photo
            defer { ChatBackgroundUITestPick.photo = previous }
            ChatBackgroundUITestPick.photo = Self.photo
            try XCTUnwrap(model.chatBackgroundAction)()

            model.chooseChatBackgroundPhoto()

            XCTAssertFalse(model.isChatBackgroundFlowPresented)
            XCTAssertFalse(model.isChatBackgroundPickerPresented)
            await waitForCalls("Choose photo writes the installed fixture") {
                $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
            }
        }
    #endif

    func testBlockingAChatKeepsTheBackgroundControls() async throws {
        let model = try await openConversation()
        let id = ConversationFixture.conversationID
        try XCTUnwrap(messages).setChatBackground(Self.photo, conversationID: id)
        try XCTUnwrap(conversations).setBlocked(true, conversationID: id)
        await waitUntil("the blocked chat shows its existing background") {
            model.composerMode == .blocked && model.canRemoveChatBackground
        }

        try XCTUnwrap(model.chatBackgroundAction)()

        assertOverflowPresentation(model)
        XCTAssertTrue(model.canRemoveChatBackground)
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

        assertOverflowPresentation(model)
    }

    private func assertOverflowPresentation(
        _ model: ConversationModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if os(iOS)
            XCTAssertTrue(model.isChatBackgroundPickerPresented, file: file, line: line)
            XCTAssertFalse(model.isChatBackgroundFlowPresented, file: file, line: line)
        #else
            XCTAssertTrue(model.isChatBackgroundFlowPresented, file: file, line: line)
            XCTAssertFalse(model.isChatBackgroundPickerPresented, file: file, line: line)
        #endif
    }
}
