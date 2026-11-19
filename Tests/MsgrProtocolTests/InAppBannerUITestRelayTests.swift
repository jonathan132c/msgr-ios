#if DEBUG
    import Foundation
    import MsgrProtocol
    import MsgrSecurity
    import MsgrStorage
    import XCTest

    final class InAppBannerUITestRelayTests: XCTestCase {
        private var directory: URL?

        override func tearDownWithError() throws {
            if let directory {
                try FileManager.default.removeItem(at: directory)
            }
        }

        private func receiver(_ callbacks: BannerRelayCallbacks) throws -> InAppBannerUITestRelay.Receiver {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            self.directory = directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let keys = InMemoryKeychain()
            try InAppBannerUITestRelay.installIdentity(in: keys)
            let database = try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keys
            )
            return InAppBannerUITestRelay.makeReceiver(
                database: database, keychain: keys, localAci: "00000000-0000-4000-8000-000000000001",
                onNewText: { await callbacks.append($0) }
            )
        }

        func testRealDecryptCommitsBeforeCallbackAndReturnsOneLocalRoute() async throws {
            let callbacks = BannerRelayCallbacks()
            let receiver = try receiver(callbacks)
            try await receiver.relay.prepare()
            let initial = await callbacks.ids
            XCTAssertTrue(initial.isEmpty, "prewarming must not announce a fabricated text")
            try await receiver.relay.send(from: InAppBannerUITestRelay.mara, body: "Coffee?")
            let ids = await callbacks.ids
            XCTAssertEqual(ids.count, 1)
            let id = try XCTUnwrap(ids.first)
            XCTAssertEqual(try receiver.messages.notificationPreview(messageID: id), "Coffee?")
            XCTAssertNotNil(try receiver.messages.notificationConversation(messageID: id))
        }

        func testRealSenderKeyGroupMentionWithPreviewsOff() async throws {
            let callbacks = BannerRelayCallbacks()
            let receiver = try receiver(callbacks)
            try await receiver.relay.prepare()
            try receiver.messages.setMuted(true, conversationID: "banner-group")
            try await receiver.relay.send(from: InAppBannerUITestRelay.mara, body: "Meeting moved", group: true)
            try await receiver.relay.send(from: InAppBannerUITestRelay.mara, body: "@rOwAn open?", group: true)
            let ids = await callbacks.ids
            XCTAssertEqual(ids.count, 2)
            let messages = try ids.map {
                try XCTUnwrap(receiver.messages.inAppBannerMessage(
                    messageID: $0, localAci: "00000000-0000-4000-8000-000000000001", previewsOn: false
                ))
            }
            XCTAssertEqual(messages.map(\.mentionsSelf), [false, true])
            XCTAssertTrue(messages.allSatisfy(\.isGroup))
            XCTAssertTrue(messages.allSatisfy { $0.preview == nil })
        }

        func testCorruptSignalCiphertextProducesGenericSystemOutcome() async throws {
            let callbacks = BannerRelayCallbacks()
            let receiver = try receiver(callbacks)
            try await receiver.relay.prepare()
            try await receiver.relay.send(from: InAppBannerUITestRelay.mara, body: "secret", corrupt: true)
            let ids = await callbacks.ids
            XCTAssertEqual(ids.count, 1)
            let id = try XCTUnwrap(ids.first)
            XCTAssertNil(try receiver.messages.notificationPreview(messageID: id))
            let conversation = try XCTUnwrap(receiver.messages.notificationConversation(messageID: id))
            let snapshot = try receiver.messages.snapshot(conversationID: conversation)
            let row = try XCTUnwrap(snapshot.messages.first { $0.id == id })
            XCTAssertEqual(row.kind, .system)
            XCTAssertEqual(row.systemType, .undecryptable)
            XCTAssertNil(row.body)
        }
    }

    private actor BannerRelayCallbacks {
        private(set) var ids: [String] = []
        func append(_ id: String) {
            ids.append(id)
        }
    }
#endif
