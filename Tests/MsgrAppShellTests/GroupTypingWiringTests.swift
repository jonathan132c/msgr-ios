import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-22.2-IOS: the production `LiveConversationMessaging` — the seam the group composer's `ConversationModel`
/// drives — sends a GROUP conversation's typing through the group send path (`PUT /groups/{id}/messages`) and a direct
/// one's 1:1 as before (envelope type `typing`), with no outgoing cue either way. Red against the pre-22.2 seam, which
/// resolved every conversation's peer 1:1 and threw `.conversationNotFound` for a group (swallowed by the model).
@MainActor
final class GroupTypingWiringTests: XCTestCase {
    private var groupRoute: String {
        "PUT /v1/groups/\(OutgoingSoundRig.groupID)/messages"
    }

    func testAGroupConversationsTypingTakesTheGroupSendPath() async throws {
        let rig = try await OutgoingSoundRig.make(typingIndicators: true)
        defer { rig.remove() }
        try rig.saveGroup(members: [rig.me.credential.aci, rig.peer.credential.aci], senderKeyDistributed: true)
        rig.me.server.on(groupRoute, .json(200, "{}"))
        // MSGR-11.167-IOS: a typing hands out no session or sender key, so the peer first gets both the way production
        // does — through a group text.
        try await rig.live.sendText(
            conversationID: OutgoingSoundRig.groupConversationID,
            body: "hello",
            quoteMessageID: nil,
            linkPreview: nil,
            messageID: nil
        )
        let batchesBefore = rig.me.server.requests(groupRoute).count
        let cuesBefore = rig.sounds.outgoingCount

        try await rig.live.sendTyping(.started, conversationID: OutgoingSoundRig.groupConversationID)

        let batches = rig.me.server.requests(groupRoute)
        XCTAssertEqual(batches.count, batchesBefore + 1, "the group typing did not go as one group batch")
        let batch = try MsgrWire.makeDecoder().decode(
            GroupMessageBatch.self,
            from: XCTUnwrap(batches.last?.httpBody)
        )
        XCTAssertEqual(batch.messages.map(\.destinationAci), [rig.peer.credential.aci])
        XCTAssertEqual(batch.messages.map(\.type), ["ciphertext"])
        XCTAssertEqual(rig.sounds.outgoingCount, cuesBefore, "a typing played the outgoing cue")
    }

    func testADirectConversationsTypingStaysOneToOne() async throws {
        let rig = try await OutgoingSoundRig.make(typingIndicators: true)
        defer { rig.remove() }
        try rig.saveGroup(members: [rig.me.credential.aci, rig.peer.credential.aci], senderKeyDistributed: true)

        try await rig.live.sendTyping(.started, conversationID: rig.directID)

        XCTAssertTrue(rig.me.server.requests(groupRoute).isEmpty, "a direct typing reached the group route")
        let body = try XCTUnwrap(rig.me.server.requests(rig.peerMessagesRoute).last?.httpBody, "no 1:1 typing")
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        XCTAssertEqual(Set(batch.messages.map(\.type)), [TypingEnvelope.type])
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a typing played the outgoing cue")
    }
}
