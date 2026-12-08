import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-6.12-IOS (Jira MSGR-640, send half): the composer's attachment in a GROUP conversation goes through the
/// production `ConversationModel.sendAttachment()` into the REAL `LiveConversationMessaging`, which must take the group
/// branch — before the fix it resolved a 1:1 recipient and refused every group with the generic notice. An accepted
/// group attachment is uploaded once, reaches `sent`, plays the outgoing cue and donates its conversation exactly once
/// (MSGR-20.2 / MSGR-28.1); a refused one does neither. Every wait is on the fake's own signal or the call's return.
@MainActor
final class GroupAttachmentWiringTests: XCTestCase {
    func testAnAcceptedGroupAttachmentIsSentCuesAndDonatesOnce() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        // A group whose only member is this account: the group path accepts it without any recipient device.
        try rig.saveGroup(members: [rig.me.credential.aci], senderKeyDistributed: true)
        rig.scriptUpload(.json(200, rig.uploadTarget()))
        rig.me.server.on(OutgoingSoundRig.objectRoute, RouteResponse(status: 200, body: Data()))
        let model = rig.model(OutgoingSoundRig.groupConversationID)

        let played = rig.sounds.outgoingPlayed("the group attachment played the outgoing cue")
        let donated = rig.donations.donated("the group attachment donated its conversation")
        model.pickAttachment(OutgoingSoundRig.document())
        model.sendAttachment()
        await fulfillment(of: [played, donated], timeout: 30)

        XCTAssertEqual(rig.sounds.outgoingCount, 1, "an accepted group attachment plays message_outgoing exactly once")
        XCTAssertEqual(
            rig.donations.donations,
            [ConversationDonation(conversationID: OutgoingSoundRig.groupConversationID, title: "Book club")]
        )
        XCTAssertEqual(rig.me.server.requests(OutgoingSoundRig.uploadRoute).count, 1, "one upload-url")
        XCTAssertEqual(rig.me.server.requests(OutgoingSoundRig.objectRoute).count, 1, "one ciphertext upload")
        XCTAssertTrue(rig.me.server.requests(rig.peerMessagesRoute).isEmpty, "a 1:1 envelope carried it")
        XCTAssertNil(model.attachmentNotice)
        XCTAssertFalse(model.sendFailed)
        let messages = try MessageStore(database: rig.me.database)
            .snapshot(conversationID: OutgoingSoundRig.groupConversationID).messages
        let row = try XCTUnwrap(messages.first { $0.direction == .outgoing && !$0.attachments.isEmpty })
        XCTAssertEqual(row.status, .sent)
        XCTAssertEqual(row.attachments.first?.fileName, "minutes.pdf")
    }

    /// The roster cannot be refreshed and the sender key is still owed: the group path refuses with nothing uploaded,
    /// no cue and no donation.
    func testARefusedGroupAttachmentUploadsNothingAndStaysSilent() async throws {
        let rig = try await OutgoingSoundRig.make()
        defer { rig.remove() }
        try rig.saveGroup(members: [rig.me.credential.aci, rig.peer.credential.aci], senderKeyDistributed: false)
        rig.scriptUpload(.json(200, rig.uploadTarget()))

        do {
            try await rig.live.sendAttachment(
                conversationID: OutgoingSoundRig.groupConversationID, draft: OutgoingSoundRig.document()
            )
            XCTFail("a group attachment was sent without a confirmed roster while its sender key was owed")
        } catch {
            XCTAssertEqual(error as? AttachmentSendRefusal, .failed)
        }

        XCTAssertTrue(rig.me.server.requests(OutgoingSoundRig.uploadRoute).isEmpty, "an upload left anyway")
        XCTAssertEqual(rig.sounds.outgoingCount, 0, "a refused group attachment must not sound")
        XCTAssertEqual(rig.donations.donations, [], "a refused group attachment must not be donated")
    }
}
