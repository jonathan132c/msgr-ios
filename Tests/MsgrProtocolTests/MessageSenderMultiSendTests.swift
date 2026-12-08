import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.14-IOS AC2 over real parties (LibSignalClient sessions, encrypted stores, the stub relay and object store):
/// Rose sends ONE capture with the caption "hi" to three chats. Exactly one attachment upload reaches the object store
/// and each chat gets its own separately encrypted message carrying the SAME pointer and the caption; the chats move to
/// the top of the chat list with the sending tick (`ChatListTick.sending` while in flight, then `sent`); My story
/// posts through the MSGR-23.9-IOS story path to its current audience; a relay failure for one chat leaves only that
/// chat's row pending (its retry state, still the sending tick).
final class MessageSenderMultiSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Scene {
        let rose: MessagingParty
        let sender: MessageSender
        let peers: [MessagingParty]
        let chats: [String]
        /// An older chat with a message, listed first before the send.
        let older: String
    }

    /// Rose and three accepted peers; `failing` names the peer whose relay answers 500.
    private func scene(failing: Int? = nil) async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root)
        var peers: [MessagingParty] = []
        var chats: [String] = []
        for (index, name) in ["mara", "jonas", "dad"].enumerated() {
            let peer = try MessagingFixture.party(name, in: root)
            let upload = try await MessagingFixture.publish(peer)
            if index == failing {
                try rose.server.on(
                    "GET /v1/keys/\(peer.aci)/*",
                    MessagingFixture.bundle(
                        upload,
                        [MessagingFixture.device(upload, deviceId: peer.deviceId, registrationId: peer.registrationId)]
                    )
                )
                rose.server.on(rose.putMessages(to: peer.aci), .json(500, "{}"))
            } else {
                try MessagingFixture.connect(rose, to: peer, upload: upload)
            }
            try chats.append(rose.conversations.openOrCreateDirectConversation(aci: peer.aci))
            peers.append(peer)
        }
        // A group-kind row, so it is never part of My story's audience (direct chats only).
        let older = UUID().uuidString.lowercased()
        try rose.conversations.insertConversation(NewConversation(id: older, kind: .group, title: "Older"))
        try rose.conversations.insertMessage(
            NewMessage(id: UUID().uuidString.lowercased(), conversationID: older, timestamp: 1000, body: "old")
        )
        return Scene(
            rose: rose, sender: AttachmentFixture.sender(for: rose, root: root), peers: peers, chats: chats,
            older: older
        )
    }

    private static func photo() throws -> OutgoingAttachmentSource {
        try OutgoingAttachmentSource(
            content: .data(AttachmentFixture.photo(side: 64)), contentType: "image/jpeg", fileName: nil,
            durationMs: nil, viewOnce: false
        )
    }

    /// Scripts the one upload for `source`; returns the attachment id.
    private func scriptUpload(_ party: MessagingParty, _ source: OutgoingAttachmentSource) throws -> String {
        guard case let .data(data) = source.content else { throw MessageSendFailure.attachmentUploadFailed }
        let id = UUID().uuidString.lowercased()
        let stripped = try ImageMetadataStripper.strip(data).data
        AttachmentFixture.scriptUpload(
            party, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.count))
        )
        return id
    }

    /// `recipient`'s document from Rose's LAST 1:1 batch to it, decrypted through its own identity.
    private func document(from rose: MessagingParty, to recipient: MessagingParty) throws -> ContentDocument {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: recipient)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: recipient.aci, deviceId: UInt32(recipient.deviceId)),
            sessionStore: recipient.party.store,
            identityStore: recipient.party.store,
            preKeyStore: recipient.party.store,
            signedPreKeyStore: recipient.party.store,
            kyberPreKeyStore: recipient.party.store,
            context: NullContext()
        )
        return try ContentDocument.decode(ContentPadding.unpad(padded))
    }

    // MARK: - AC2: one upload, three separately encrypted messages with the same pointer and the caption

    func testThreeChatsGetOneUploadAndThreeMessagesWithTheSamePointerAndCaption() async throws {
        let scene = try await scene()
        let source = try Self.photo()
        let id = try scriptUpload(scene.rose, source)

        let outcome = try await scene.sender.sendCaptureToMany(
            source, caption: " hi ", conversationIDs: scene.chats, myStory: false, hd: false, groups: nil
        )

        XCTAssertEqual(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).count, 1, "one upload-url")
        XCTAssertEqual(scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").count, 1, "one PUT")
        XCTAssertEqual(outcome.failedConversationIDs, [])
        XCTAssertFalse(outcome.storyFailed)
        var pointers: [ContentDocument.Attachment] = []
        var ciphertexts: [Data] = []
        for peer in scene.peers {
            let batches = try scene.rose.batches(to: peer.aci)
            XCTAssertEqual(batches.count, 1, "one message per chat")
            try ciphertexts.append(XCTUnwrap(batches.first?.messages.first?.content))
            guard case let .attachment(_, body, attachments, _, _) = try document(from: scene.rose, to: peer) else {
                return XCTFail("\(peer.aci) did not receive an attachment document")
            }
            XCTAssertEqual(body, "hi", "the caption travels with every message")
            XCTAssertEqual(attachments.count, 1)
            try pointers.append(XCTUnwrap(attachments.first))
        }
        XCTAssertEqual(Set(pointers.map(\.attachmentId)), [id], "every chat names the one upload")
        XCTAssertTrue(pointers.allSatisfy { $0 == pointers[0] }, "the pointers differ")
        XCTAssertEqual(Set(ciphertexts).count, 3, "the three messages are separately encrypted")

        for chat in scene.chats {
            let messageID = try XCTUnwrap(outcome.messageIDs[chat])
            XCTAssertEqual(try MessagingFixture.column(scene.rose.database, "status", messageID: messageID), "sent")
            XCTAssertEqual(try MessagingFixture.column(scene.rose.database, "body", messageID: messageID), "hi")
            let rows = try scene.rose.messages.attachments(messageID: messageID)
            XCTAssertEqual(rows.map(\.remoteID), [id], "the row stored before the upload never got its id")
        }
        let order = try scene.rose.conversations.snapshot(ChatListQuery()).entries.map(\.id)
        XCTAssertEqual(Set(order.prefix(3)), Set(scene.chats), "the three chats sort to the top of the chat list")
        XCTAssertEqual(order.last, scene.older)
    }

    // MARK: - AC2: a relay failure for one chat leaves only that chat in its retry state

    func testARelayFailureForOneChatLeavesOnlyThatRowPending() async throws {
        let scene = try await scene(failing: 1)
        let source = try Self.photo()
        _ = try scriptUpload(scene.rose, source)

        let outcome = try await scene.sender.sendCaptureToMany(
            source, caption: "hi", conversationIDs: scene.chats, myStory: false, hd: false, groups: nil
        )

        XCTAssertEqual(outcome.failedConversationIDs, [scene.chats[1]])
        let statuses: [String?] = try scene.chats.map { chat in
            try MessagingFixture.column(scene.rose.database, "status", messageID: XCTUnwrap(outcome.messageIDs[chat]))
        }
        XCTAssertEqual(statuses, ["sent", nil, "sent"], "the failed chat stays pending (its retry state); others sent")
        XCTAssertEqual(try scene.rose.batches(to: scene.peers[2].aci).count, 1, "the chat after the failure was sent")
        let order = try scene.rose.conversations.snapshot(ChatListQuery()).entries.map(\.id)
        XCTAssertEqual(Set(order.prefix(3)), Set(scene.chats), "the failed chat still moves to the top")
        let ticks = try scene.rose.conversations.snapshot(ChatListQuery()).entries.prefix(3)
            .reduce(into: [String: ChatListTick?]()) { $0[$1.id] = $1.outgoingTick }
        XCTAssertEqual(ticks[scene.chats[1]], .some(.sending), "the failed chat's row keeps its pending tick")
        XCTAssertEqual(ticks[scene.chats[0]], .some(.sent))
        XCTAssertEqual(ticks[scene.chats[2]], .some(.sent))
    }

    // MARK: - AC2: while the send runs, the three chats sit at the top of the chat list with the sending tick

    func testWhileSendingThePickedChatsSitAtTheTopWithTheSendingTick() async throws {
        let scene = try await scene()
        let source = try Self.photo()
        _ = try scriptUpload(scene.rose, source)
        let route = scene.rose.putMessages(to: scene.peers[0].aci)
        let held = expectation(description: "the first chat's message reached the relay")
        scene.rose.server.hold(route) { held.fulfill() }
        let sender = scene.sender
        let chats = scene.chats
        let sending = Task {
            try await sender.sendCaptureToMany(
                source, caption: "hi", conversationIDs: chats, myStory: false, hd: false, groups: nil
            )
        }

        await fulfillment(of: [held], timeout: 10)
        let during = try scene.rose.conversations.snapshot(ChatListQuery()).entries
        scene.rose.server.release(route)
        let outcome = try await sending.value

        XCTAssertEqual(Set(during.prefix(3).map(\.id)), Set(chats), "the picked chats are not at the top while sending")
        XCTAssertEqual(during.prefix(3).map(\.outgoingTick), [.sending, .sending, .sending], "no sending tick")
        XCTAssertEqual(during.last?.id, scene.older)
        XCTAssertNil(during.last?.outgoingTick, "an incoming newest message shows a tick")
        XCTAssertEqual(outcome.failedConversationIDs, [])
        let after = try scene.rose.conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(after.prefix(3).map(\.outgoingTick), [.sent, .sent, .sent], "the tick did not move to sent")
    }

    // MARK: - AC2: My story through the MSGR-23.9-IOS story send path with its current audience

    func testMyStoryPostsTheSamePointerToTheCurrentAudience() async throws {
        let scene = try await scene()
        let source = try Self.photo()
        let id = try scriptUpload(scene.rose, source)

        let outcome = try await scene.sender.sendCaptureToMany(
            source, caption: "hi", conversationIDs: [scene.chats[0]], myStory: true, hd: false, groups: nil
        )

        XCTAssertFalse(outcome.storyFailed)
        XCTAssertEqual(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).count, 1, "still ONE upload")
        // Every accepted peer is My story's audience: each got a `story` batch naming the same upload.
        for peer in scene.peers {
            let types = try scene.rose.batches(to: peer.aci).map { $0.messages.map(\.type) }
            XCTAssertTrue(types.contains(["story"]), "\(peer.aci) got no story")
        }
        let story = try document(from: scene.rose, to: scene.peers[1])
        guard case let .story(posted) = story else { return XCTFail("not a story: \(story)") }
        XCTAssertEqual(posted.attachment?.attachmentId, id)
        XCTAssertEqual(posted.caption, "hi")
        XCTAssertNil(posted.text)
    }

    // MARK: - AC2: the single upload failing leaves every picked chat in its retry state

    func testAFailedUploadLeavesEveryPickedChatPendingWithItsCaption() async throws {
        let scene = try await scene()
        scene.rose.server.on(AttachmentFixture.uploadURLRoute, .json(500, "{}"))
        let photo = try Self.photo()

        do throws(MessageSendFailure) {
            try await scene.sender.sendCaptureToMany(
                photo, caption: "hi", conversationIDs: scene.chats, myStory: true, hd: false, groups: nil
            )
            XCTFail("a capture whose upload failed was reported sent")
        } catch {
            XCTAssertEqual(error, .network, "the relay's upload error is the thrown failure")
        }
        for chat in scene.chats {
            let messages = try scene.rose.messages.snapshot(conversationID: chat).messages
            XCTAssertEqual(messages.count, 1, "the picked chat has no message in its retry state")
            let message = try XCTUnwrap(messages.first)
            let status: String? = try MessagingFixture.column(scene.rose.database, "status", messageID: message.id)
            XCTAssertNil(status, "the pending message is not in its retry state")
            XCTAssertEqual(message.body, "hi")
            XCTAssertEqual(message.attachments.count, 1, "the pending message lost its capture")
        }
        let entries = try scene.rose.conversations.snapshot(ChatListQuery()).entries
        XCTAssertEqual(Set(entries.prefix(3).map(\.id)), Set(scene.chats), "the picked chats are not at the top")
        XCTAssertEqual(entries.prefix(3).map(\.outgoingTick), [.sending, .sending, .sending], "no retry state")
        for peer in scene.peers {
            XCTAssertTrue(try scene.rose.batches(to: peer.aci).isEmpty, "a message left without its upload")
        }
    }

    // MARK: - A group chat gets the same document through the group send path

    func testAGroupChatGetsOneGroupBatchCarryingTheCapture() async throws {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let sender = AttachmentFixture.sender(for: alice, root: root)
        let source = try Self.photo()
        let id = try scriptUpload(alice, source)
        let conversation = try XCTUnwrap(group.alice.groups.conversationID(groupID: group.id))
        let batchesBefore = alice.server.requests(group.putGroupMessages).count

        let outcome = try await sender.sendCaptureToMany(
            source, caption: "hi", conversationIDs: [conversation], myStory: false, hd: false,
            groups: group.alice.groups
        )

        XCTAssertEqual(outcome.failedConversationIDs, [])
        XCTAssertEqual(alice.server.requests(AttachmentFixture.uploadURLRoute).count, 1)
        XCTAssertEqual(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").count, 1)
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, batchesBefore + 1, "one group batch")
        let messageID = try XCTUnwrap(outcome.messageIDs[conversation])
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: messageID), "sent")
    }

    func testNothingPickedUploadsNothing() async throws {
        let scene = try await scene()
        let outcome = try await scene.sender.sendCaptureToMany(
            Self.photo(), caption: nil, conversationIDs: [], myStory: false, hd: false, groups: nil
        )
        XCTAssertEqual(outcome.messageIDs, [:])
        XCTAssertTrue(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).isEmpty)
    }
}
